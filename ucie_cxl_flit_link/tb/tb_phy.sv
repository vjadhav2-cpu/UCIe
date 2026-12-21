`timescale 1ns/1ps
// Two PHY models with their shared sidebands, routers, and mainband channels.
// Scripted RDI Adapters replace the real ones, so requests can cross, be
// refused, or come late in ways two cooperating Adapters never produce.
// Expected message names are written out here, not taken from the DUT package.
module tb_phy;
    import ucie_flit_pkg::*;
    import reference_pkg::*;
    localparam int NAK=24,TMO=400,RTC=10,LERR=40;
    logic clk=0; always #5 clk=~clk;
    logic rst_n=0;
    logic [1:0] enable=3,retrain=0,wake_hold=0,wake_req=0,clk_ack=0,wake_ack,clk_req,inband;
    logic [1:0][3:0] req='0,sts;
    logic [1:0] linkerror=0,stallreq,stallack=0,valid=0,trdy,rx_valid,ln_valid,ch_valid,remote;
    logic [1:0][511:0] data='0,rx_data,ln_data,ch_data;
    logic [1:0] allow=3,drop=0,inj_v=0;
    bit drop_training=0;                // drop only training messages
    sb_packet_t inj,tx[2],lk[2],ph[2],ad[2];
    logic [1:0] tx_v,tx_r,lk_v,ph_v,pend,awk,ovf,ad_v;
    logic [1:0] ck_tx,ck_rx;
    logic [1:0][2:0] spd='{default:3'd1},wid='{default:3'd4},spd_o,wid_o;
    for (genvar e=0;e<2;e++) begin : g
        ucie_phy_model #(.READY_CYCLES(6),.RETRAIN_CYCLES(RTC),.LOSS_CYCLES(16),.LINKERROR_CYCLES(LERR),
            .PM_NAK_CYCLES(NAK),.HS_TIMEOUT_CYCLES(TMO)) u_phy(.clk(clk),.rst_n(rst_n),.enable_i(enable[e]),
            .tx_allow_i(1'b1),.retrain_i(retrain[e]),.wake_hold_i(wake_hold[e]),.lp_wake_req_i(wake_req[e]),
            .lp_clk_ack_i(clk_ack[e]),.pl_wake_ack_o(wake_ack[e]),.pl_clk_req_o(clk_req[e]),
            .pl_inband_pres_o(inband[e]),.lp_state_req_i(req[e]),.lp_linkerror_i(linkerror[e]),
            .pl_state_sts_o(sts[e]),.pl_stallreq_o(stallreq[e]),.lp_stallack_i(stallack[e]),
            .lp_data_i(data[e]),.lp_valid_i(valid[e]),.lp_irdy_i(valid[e]),.pl_trdy_o(trdy[e]),
            .pl_data_o(rx_data[e]),.pl_valid_o(rx_valid[e]),.channel_data_o(ln_data[e]),
            .channel_valid_o(ln_valid[e]),.channel_data_i(ch_data[e]),.channel_valid_i(ch_valid[e]),
            .speed_i(spd[e]),.width_i(wid[e]),.pl_speedmode_o(spd_o[e]),.pl_lnk_cfg_o(wid_o[e]),
            .sb_packet_i(ph[e]),.sb_valid_i(ph_v[e]),.sb_fault_i(ovf[e]),.sb_packet_o(tx[e]),
            .sb_valid_o(tx_v[e]),.sb_ready_i(tx_r[e]),.sb_pending_i(pend[e]),.sb_adapter_awake_o(awk[e]),
            .linkerror_remote_o(remote[e]),.clk_on_o(ck_tx[e]),.clk_on_i(ck_rx[e]));
        ucie_mainband_channel u_mb(.clk(clk),.rst_n(rst_n),.data_i(ln_data[e]),.valid_i(ln_valid[e]),
            .xor_mask_i('0),.data_o(ch_data[1-e]),.valid_o(ch_valid[1-e]),
            .clk_on_i(ck_tx[e]),.clk_on_o(ck_rx[1-e]));
        ucie_sideband_transport u_sb(.clk(clk),.rst_n(rst_n),.allow_i(1'b1),.drop_i(1'b0),.packet_i('0),
            .xor_mask_i('0),.valid_i(1'b0),.ready_o(),.credit_return_o(),.phy_packet_i(tx[e]),
            .phy_valid_i(tx_v[e]),.phy_allow_i(allow[e]),.phy_drop_i(drop[e] && !(drop_training && tx[e][23:16] inside {1,2})),.phy_ready_o(tx_r[e]),
            .packet_o(lk[1-e]),.valid_o(lk_v[1-e]));
        ucie_sideband_router u_rt(.clk(clk),.rst_n(rst_n),.packet_i(inj_v[e] ? inj : lk[e]),
            .valid_i(lk_v[e] || inj_v[e]),.adapter_awake_i(awk[e]),.pending_o(pend[e]),.overflow_o(ovf[e]),
            .adapter_packet_o(ad[e]),.adapter_valid_o(ad_v[e]),.phy_packet_o(ph[e]),.phy_valid_o(ph_v[e]));
    end
    // ------------------------- scripted Adapter ----------------------------------
    // want: target state. The driver turns it into legal RDI requests.
    logic [1:0][3:0] want='{default:ST_ACTIVE};
    logic [1:0] hold_active=0;          // do not request Active (entry held back)
    logic [1:0] random_delay=0,traffic=3;
    bit taken[2]; logic [1:0] cq=0; logic [3:0] old[2],prev[2]; bit nop_done[2],from_l1[2]; int sent[2],got[2],cases=0,cycle=0;
    int n_trans[16][16]; bit [15:0] seen[2];
    string name="";
    always @(negedge clk) for (int e=0;e<2;e++) begin
        automatic bit slow=random_delay[e] && $urandom_range(3)!=0;
        automatic bit g=sts[e] inside {ST_RESET,ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED};
        if (!rst_n) begin
            req[e]=ST_NOP; wake_req[e]=0; clk_ack[e]=0; cq[e]=0; stallack[e]=0; valid[e]=0; nop_done[e]=0;
        end else begin
            if (clk_req[e]!=clk_ack[e] && cq[e]==clk_req[e] && !slow) clk_ack[e]=clk_req[e];
            cq[e]=clk_req[e];
            if (sts[e] inside {ST_RESET,ST_RETRAIN}==0) nop_done[e]=0;
            case (sts[e])
                ST_RESET: if (!inband[e] || hold_active[e]) begin req[e]=ST_NOP; nop_done[e]=0; end
                    else if (!nop_done[e]) begin req[e]=ST_NOP; if (wake_req[e] && wake_ack[e]) nop_done[e]=1; end
                    else if (!slow) req[e]=ST_ACTIVE;
                ST_RETRAIN: if (want[e] inside {ST_LINKRESET,ST_DISABLED}) req[e]=want[e];
                    else if (!nop_done[e] && !from_l1[e]) begin req[e]=ST_NOP; nop_done[e]=1; end
                    else if (!slow && !hold_active[e]) req[e]=ST_ACTIVE;
                // A PM request stays until resolved.
                ST_ACTIVE: if (!(req[e] inside {ST_L1,ST_L2}) && !slow) req[e]=want[e];
                ST_PMNAK: if (!slow) begin req[e]=ST_ACTIVE; if (want[e] inside {ST_L1,ST_L2}) want[e]=ST_ACTIVE; end
                ST_LINKERROR: req[e]=want[e]==ST_LINKERROR ? ST_NOP : ST_ACTIVE;
                // An older Active request must not turn into an exit request.
                ST_LINKRESET,ST_DISABLED: if (prev[e]!=sts[e]) req[e]=sts[e];
                    else if (sts[e]==ST_DISABLED) begin if (want[e]==ST_ACTIVE && !slow) req[e]=ST_ACTIVE; end
                    else if (want[e] inside {ST_ACTIVE,ST_DISABLED} && !slow) req[e]=want[e];
                default: if (want[e]!=sts[e] && !slow) req[e]=want[e]; // L1, L2
            endcase
            prev[e]=sts[e];
            from_l1[e]=sts[e]==ST_L1 || (sts[e]==ST_RETRAIN && from_l1[e]);
            if (!wake_req[e]) wake_req[e]=g && !wake_ack[e] && (req[e]!=sts[e] || linkerror[e] || (sts[e]==ST_RESET && inband[e]));
            else if (wake_ack[e] && (!g || (req[e]==sts[e] && !linkerror[e] && !(sts[e]==ST_RESET && inband[e])))) wake_req[e]=0;
            // Single-beat flits: stop between beats.
            if (valid[e] && taken[e]) valid[e]=0;
            if (!valid[e] && stallreq[e]!=stallack[e] && !slow) stallack[e]=stallreq[e];
            if (!valid[e] && sts[e]==ST_ACTIVE && !stallreq[e] && !stallack[e] && traffic[e] && req[e]==ST_ACTIVE &&
                $urandom_range(1)!=0) begin valid[e]=1; data[e]=512'(sent[e]+1); end
            if (!(sts[e] inside {ST_ACTIVE,ST_PMNAK})) valid[e]=0;
        end
    end
    // ------------------------- reference checks ------------------------------------
    int open_req[2]; logic [7:0] open_sc[2]; bit strict=1;
    int entered[2],first[2],last_beat[2]; logic [3:0] next_st[2]; // next_st: first state after Active
    string log[2][$],tlog[2][$]; int q0[2];      // RDI and training messages
    // Training messages by {code,subcode}.
    function automatic string tname(input logic [127:0] p);
        case ({p[23:16],p[39:32]})
            16'h9100: return "OOR"; 16'h9501: return "Req.SBINIT"; 16'h9a01: return "Rsp.SBINIT";
            16'ha500: return $sformatf("Req.Param%0d",p[67:64]); 16'haa00: return $sformatf("Rsp.Param%0d",p[67:64]);
            16'hba1e: return $sformatf("Req.Width%0d",p[55:40]); 16'hb51e: return "Rsp.Width";
            16'hba19: return "Req.Done"; 16'hb519: return "Rsp.Done";
            16'hba17: return "Req.Repair"; 16'hb517: return "Rsp.Repair";
            16'hba18: return "Req.Slower"; 16'hb518: return "Rsp.Slower";
            16'hc501: return $sformatf("Req.Start%0d",p[55:40]); 16'hca01: return $sformatf("Rsp.Start%0d",p[55:40]);
            16'he500: return "Req.TrainError"; 16'hea00: return "Rsp.TrainError";
            default: return "?";
        endcase
    endfunction
    // Raw format of a training message. Only MBINIT.PARAM has data: maximum
    // speed in [3:0] and the continuous-clock request in [9].
    function automatic bit tform(input logic [127:0] p);
        automatic bit d=p[39:32]==0 && p[23:16] inside {8'ha5,8'haa};
        automatic logic [15:0] info=p[55:40];
        return tname(p)!="?" && p===ref_sb_packet(d,p[23:16],p[39:32],info,d ? (64'h200 | 64'(p[67:64])) : 64'h0,1) &&
            (info==0 || (p[23:16]==8'h91 && info==1) || ({p[23:16],p[39:32]}==16'hba1e && info<8) ||
             (p[23:16] inside {8'hc5,8'hca} && info inside {1,2,4}));
    endfunction
    function automatic string mname(input logic [127:0] p);
        string s;
        case (p[39:32])
            8'h01: s="Active"; 8'h02: s="PMNAK"; 8'h04: s="L1"; 8'h08: s="L2"; 8'h09: s="LinkReset";
            8'h0a: s="LinkError"; 8'h0b: s="Retrain"; 8'h0c: s="Disable"; default: s="?";
        endcase
        return {p[23:16]==1 ? "Req." : "Rsp.",s};
    endfunction
    always @(posedge clk) begin
        cycle++;
        for (int e=0;e<2;e++) begin
            taken[e]=valid[e] && trdy[e];
            if (!rst_n) begin sent[e]=0; got[e]=0; open_req[e]=0; log[e].delete(); tlog[e].delete(); old[e]=ST_RESET; seen[e]=0; end
            else begin
                seen[e][sts[e]]=1;
                if (taken[e]) sent[e]++;
                if (rx_valid[e]) begin
                    if (strict) assert(int'(rx_data[e][31:0])==got[e]+1) else $fatal(1,"%s: beat lost or repeated at %0d",name,e);
                    got[e]++;
                end
                if (strict) assert(!(ch_valid[e] && !rx_valid[e])) else $fatal(1,"%s: beat arrived at %0d in state %0d",name,e,sts[e]);
                if (tx_v[e] && tx_r[e] && !(tx[e][23:16] inside {1,2})) begin
                    assert(tform(tx[e])) else $fatal(1,"%s: training message format %h",name,tx[e]);
                    tlog[e].push_back(tname(tx[e]));
                    // Training starts over: an Active request of the last attempt is void.
                    if (tname(tx[e])=="OOR") begin
                        open_req[e]=0;
                        if (strict) assert(cycle-entered[e]>=6) else $fatal(1,"%s: Reset left after %0d clocks",name,cycle-entered[e]);
                    end
                    // One clock late at most: the state was left while the message waited.
                    if (strict) assert(sts[e] inside {ST_RESET,ST_RETRAIN} || old[e] inside {ST_RESET,ST_RETRAIN})
                        else $fatal(1,"%s: %s from %0d in state %0d",name,tname(tx[e]),e,sts[e]);
                end else if (tx_v[e] && tx_r[e]) begin
                    automatic logic [7:0] sc=tx[e][39:32];
                    assert(tx[e][63:0]==ref_sb_packet(0,tx[e][23:16],sc,0,0,1)[63:0]) else $fatal(1,"%s: PHY message format",name);
                    log[e].push_back(mname(tx[e]));
                    if (tx[e][23:16]==1 && sc!=8'h0a) begin
                        if (strict) assert(open_req[e]==0) else $fatal(1,"%s: second open request from %0d",name,e);
                        open_req[e]=1; open_sc[e]=sc;
                    end else if (tx[e][23:16]==2 && sc!=8'h0a) begin
                        if (strict) assert(open_req[1-e]==1 && (sc==open_sc[1-e] || (sc==2 && open_sc[1-e] inside {4,8})))
                            else $fatal(1,"%s: response %s from %0d to nothing",name,mname(tx[e]),e);
                        open_req[1-e]=0;
                    end
                end
                if (old[e]!=sts[e]) entered[e]=cycle;
                // The forwarded clock runs on a live link and stops everywhere else.
                if (old[e]==sts[e] && cycle-entered[e]>1) assert(
                    sts[e] inside {ST_ACTIVE,ST_PMNAK,ST_RETRAIN} ? ck_tx[e] || !enable[e] : sts[e]==ST_RESET || !ck_tx[e])
                    else $fatal(1,"%s: forwarded clock %b at %0d in state %0d",name,ck_tx[e],e,sts[e]);
                if (old[e] inside {ST_ACTIVE,ST_PMNAK} && !(sts[e] inside {ST_ACTIVE,ST_PMNAK}) && next_st[e]==0) next_st[e]=sts[e];
                // Messages that let a side leave Active keep the same margin behind
                // the last beat.
                if (taken[e]) last_beat[e]=cycle;
                if (strict && sts[e] inside {ST_ACTIVE,ST_PMNAK} && tx_v[e] && tx_r[e] && tx[e][39:32]!=2)
                    assert(cycle-last_beat[e]>=4) else $fatal(1,"%s: %s %0d clocks after a beat",name,mname(tx[e]),cycle-last_beat[e]);
                // The first beat keeps a margin behind the peer's last answer, and
                // Retrain is finished before Active is confirmed.
                if (sts[e]==ST_ACTIVE && !(old[e] inside {ST_ACTIVE,ST_PMNAK})) first[e]=cycle;
                if (taken[e]) assert(cycle-first[e]>=4) else $fatal(1,"%s: beat %0d clocks after Active",name,cycle-first[e]);
                if (sts[e]==ST_RETRAIN && tx_v[e] && tx_r[e] && tx[e][23:16]==2 && mname(tx[e])=="Rsp.Active")
                    assert(cycle-entered[e]>=RTC) else $fatal(1,"%s: Active confirmed %0d clocks into Retrain",name,cycle-entered[e]);
                if (sts[e]!=old[e]) begin
                    n_trans[old[e]][sts[e]]++;
                    if (strict) assert(sts[e]!=ST_LINKERROR) else $fatal(1,"%s: LinkError at %0d from %0d",name,e,old[e]);
                    if (old[e] inside {ST_ACTIVE,ST_PMNAK} && !(sts[e] inside {ST_ACTIVE,ST_PMNAK,ST_LINKERROR,ST_RESET}))
                        assert(q0[e][0] && q0[e][1]) else $fatal(1,"%s: left Active without stall",name);
                    // Going down cancels an unanswered Active request on both sides.
                    if (sts[e] inside {ST_LINKRESET,ST_DISABLED,ST_LINKERROR} && open_req[e]==1 && open_sc[e]==1) open_req[e]=0;
                    // Through Reset the link trains again, which voids a wake-up request.
                    if (sts[e] inside {ST_LINKERROR,ST_RESET}) open_req[e]=0;
                end
                old[e]=sts[e]; q0[e]={30'b0,stallreq[e],stallack[e]};
            end
        end
    end
    // +DUMP=<substring of a case name> prints that case's messages and states.
    string dump_name="";
    initial void'($value$plusargs("DUMP=%s",dump_name));
    function automatic bit dumping();
        return dump_name!="" && name.len()>=dump_name.len() && name.substr(0,dump_name.len()-1)==dump_name;
    endfunction
    always @(posedge clk) if (rst_n && dumping()) for (int e=0;e<2;e++) begin
        if (tx_v[e] && tx_r[e]) $display("  %0d side %0d sends %s",cycle,e,
            tx[e][23:16] inside {1,2} ? mname(tx[e]) : tname(tx[e]));
        if (sts[e]!=old[e]) $display("  %0d side %0d state %0d -> %0d (request %0d)",cycle,e,old[e],sts[e],req[e]);
    end
    task automatic tick(input int n=1); repeat(n) @(negedge clk); endtask
    task automatic until_both(input logic [3:0] s,input int bound=1500);
        for (int c=0;c<bound;c++) begin if (sts[0]==s && sts[1]==s) return; tick(); end
        $fatal(1,"%s: states %0d/%0d, expected %0d; log A %p B %p",name,sts[0],sts[1],s,log[0],log[1]);
    endtask
    task automatic start(input string n,input bit s=1);
        name=n; rst_n=0; strict=s; want='{default:ST_ACTIVE}; hold_active=0; random_delay=0; traffic=3; enable=3;
        allow=3; drop=0; linkerror=0; retrain=0; inj_v=0;
        spd='{default:3'd1}; wid='{default:3'd4}; tick(4); rst_n=1; until_both(ST_ACTIVE); tick(20);
        for (int e=0;e<2;e++) begin log[e].delete(); tlog[e].delete(); end
        next_st='{0,0};
    endtask
    task automatic pass();
        want='{default:ST_ACTIVE}; random_delay=0; allow=3; hold_active=0; until_both(ST_ACTIVE,3000);
        traffic=3; tick(30); traffic=0; tick(30); until_both(ST_ACTIVE,3000);
        if (strict) assert(sent[0]==got[1] && sent[1]==got[0] && sent[0]>0 && open_req[0]+open_req[1]==0)
            else $fatal(1,"%s: beats %0d/%0d %0d/%0d, open %0d",name,sent[0],got[1],sent[1],got[0],open_req[0]+open_req[1]);
        cases++; $display("PASS %s",name);
    endtask
    task automatic expect_log(input int e,input string want_log);
        string s="";
        foreach (log[e][i]) s={s,i>0 ? " " : "",log[e][i]};
        assert(s==want_log) else $fatal(1,"%s: %0d sent '%s', expected '%s'",name,e,s,want_log);
        log[e].delete();
    endtask
    localparam string BRINGUP="OOR OOR Req.SBINIT Rsp.SBINIT Req.Param1 Rsp.Param1 Req.Width4 Rsp.Width";
    function automatic string tseq(input int e);
        string s="";
        foreach (tlog[e][i]) if (i==0) s=tlog[e][i]; else s={s," ",tlog[e][i]};
        return s;
    endfunction
    task automatic expect_tlog(input int e,input string want_log);
        assert(tseq(e)==want_log) else $fatal(1,"%s: %0d trained with '%s', expected '%s'",name,e,tseq(e),want_log);
    endtask
    // Reset with one or both sides held, without waiting for Active.
    task automatic cold(input string n,input bit s=0);
        name=n; rst_n=0; strict=s; want='{default:ST_ACTIVE}; hold_active=0; random_delay=0; traffic=3; enable=3;
        allow=3; drop=0; linkerror=0; retrain=0; inj_v=0; spd='{default:3'd1}; wid='{default:3'd4}; tick(4); rst_n=1;
    endtask
    task automatic until_state(input int e,input logic [3:0] s,input int bound);
        for (int c=0;c<bound;c++) begin if (sts[e]==s) return; tick(); end
        $fatal(1,"%s: side %0d in state %0d, expected %0d; trained %s / %s",name,e,sts[e],s,tseq(0),tseq(1));
    endtask
    task automatic check_rate(input int s,w);
        for (int e=0;e<2;e++) assert(int'(spd_o[e])==s && int'(wid_o[e])==w)
            else $fatal(1,"%s: speed %0d width %0d at %0d, expected %0d/%0d",name,spd_o[e],wid_o[e],e,s,w);
    endtask
    task automatic inject_raw(input int e,input logic [127:0] p);
        while (lk_v[e]) tick();
        inj=p; inj_v[e]=1; tick(); inj_v=0;
    endtask
    task automatic inject(input int e,input logic [7:0] code,sc,input logic [15:0] info=0);
        while (lk_v[e]) tick();
        inj=ref_sb_packet(0,code,sc,info,0,1); inj_v[e]=1; tick(); inj_v=0;
    endtask
    function automatic string sn(input logic [3:0] s);
        case (s) 1: return "Active"; 4: return "L1"; 8: return "L2"; 9: return "LinkReset"; 11: return "Retrain"; 12: return "Disable"; default: return "?"; endcase
    endfunction
    logic [3:0] targets[5]='{ST_RETRAIN,ST_L1,ST_L2,ST_LINKRESET,ST_DISABLED};
    int unsigned seed=1;
    initial begin
        void'($value$plusargs("SEED=%d",seed)); void'($urandom(seed));
        // PHY-01 exact message sequences, requested by either side
        begin
            name="PHY-01_bringup"; tick(4); rst_n=1; until_both(ST_ACTIVE); tick(10);
            for (int e=0;e<2;e++) begin
                assert(log[e].size()==2 && log[e][0]=="Req.Active" && log[e][1]=="Rsp.Active") else $fatal(1,"bring-up %p",log[e]);
                expect_tlog(e,{BRINGUP," Req.Done Rsp.Done"});
            end
            pass();
        end
        // Response withheld until the second Adapter asks for Active.
        for (int e=0;e<2;e++) begin
            name=$sformatf("PHY-02_late_active_request_%0d",e); rst_n=0; traffic=3; tick(4); rst_n=1; hold_active[1-e]=1; tick(300);
            assert(sts=='0 && log[e].size()==1 && log[e][0]=="Req.Active" && log[1-e].size()==0)
                else $fatal(1,"PHY-02 early answer %p %p",log[e],log[1-e]);
            pass();
        end
        for (int t=0;t<5;t++) for (int e=0;e<2;e++) begin
            automatic logic [3:0] s=targets[t];
            if (s==ST_L1 || s==ST_L2) continue;
            start($sformatf("PHY-03_%s_by_%0d",sn(s),e));
            want[e]=s;
            if (s==ST_RETRAIN) begin
                for (int c=0;c<200 && sts[e]!=s;c++) tick();
                want[e]=ST_ACTIVE; until_both(ST_ACTIVE);
                // Order of the two Active messages depends on which side is first.
                assert(log[e].size()==3 && log[1-e].size()==3 && log[e][0]=="Req.Retrain" && log[1-e][0]=="Rsp.Retrain")
                    else $fatal(1,"%s: %p %p",name,log[e],log[1-e]);
            end else begin
                until_both(s); tick(10);
                expect_log(e,{"Req.",sn(s)}); expect_log(1-e,{"Rsp.",sn(s)});
            end
            pass();
        end
        for (int k=0;k<4;k++) begin // PM needs both sides; either side wakes
            automatic logic [3:0] s=k<2 ? ST_L1 : ST_L2;
            start($sformatf("PHY-04_%s_wake_by_%0d",sn(s),k%2));
            want='{default:s}; until_both(s); tick(20);
            for (int e=0;e<2;e++) assert(log[e].size()==2 && log[e][0]!=log[e][1]) else $fatal(1,"%s: %p",name,log[e]);
            expect_log(0,log[0][0]=="Rsp.L1" || log[0][0]=="Rsp.L2" ? {"Rsp.",sn(s)," Req.",sn(s)} : {"Req.",sn(s)," Rsp.",sn(s)});
            log[1].delete(); want[k%2]=ST_ACTIVE;
            for (int c=0;c<400 && sts[1-k%2]==s;c++) tick();
            assert(sts[1-k%2]==(k<2 ? ST_RETRAIN : ST_RESET) && log[k%2][0]=="Req.Active") else $fatal(1,"%s: peer woke to %0d",name,sts[1-k%2]);
            pass();
        end
        // PMNAK: only one side wants PM
        for (int k=0;k<4;k++) begin
            automatic int c0,e=k%2;
            start($sformatf("PHY-05_PMNAK_%s_from_%0d",k<2 ? "L1" : "L2",e)); want[e]=k<2 ? ST_L1 : ST_L2;
            for (int c=0;c<400 && log[e].size()==0;c++) tick();
            c0=cycle;
            for (int c=0;c<400 && sts[e]!=ST_PMNAK;c++) tick();
            assert(sts[e]==ST_PMNAK && cycle-c0>=NAK && cycle-c0<=NAK+12) else $fatal(1,"%s: refused after %0d",name,cycle-c0);
            expect_log(1-e,"Rsp.PMNAK"); pass();
        end
        // PM accepted late, inside the window
        start("PHY-05_PM_second_side_late"); want[0]=ST_L1; tick(NAK-8); want[1]=ST_L1; until_both(ST_L1); pass();
        // PHY-06 every pair of crossing requests at every small offset
        for (int a=0;a<5;a++) for (int b=0;b<5;b++) for (int d=0;d<10;d++) begin
            automatic logic [3:0] x=targets[a],y=targets[b],hi;
            automatic string n=$sformatf("PHY-06_%s_vs_%s_%0d_apart",sn(x),sn(y),d);
            if ((x==ST_L1 && y==ST_L2) || (x==ST_L2 && y==ST_L1)) continue;
            start(n); want[0]=x; tick(d); want[1]=y; tick(60);
            hi=x==ST_DISABLED || y==ST_DISABLED ? ST_DISABLED : x==ST_LINKRESET || y==ST_LINKRESET ? ST_LINKRESET : ST_RESET;
            // Both sides must reach the higher state; a side may already have left it.
            if (hi==ST_RESET && x==y) hi=x;
            if (hi!=ST_RESET) for (int c=0;c<400 && !(seen[0][hi] && seen[1][hi]);c++) tick();
            assert(hi==ST_RESET || (seen[0][hi] && seen[1][hi])) else $fatal(1,"%s: state %0d not reached: %p %p",name,hi,log[0],log[1]);
            // Requests sent in the same clock cross: both sides go straight to the higher state.
            if (d==0 && x!=y) begin
                automatic logic [3:0] top=hi!=ST_RESET ? hi : ST_RETRAIN;
                assert(next_st[0]==top && next_st[1]==top)
                    else $fatal(1,"%s: left Active for %0d/%0d, expected %0d",name,next_st[0],next_st[1],top);
            end
            tick(5); want='{default:ST_ACTIVE}; pass();
        end
        // Both sides ask for Active in Retrain, then both want to go down before
        // either answered: they finish the Active entry and go down from there.
        for (int k=0;k<2;k++) begin
            automatic logic [3:0] s=k!=0 ? ST_DISABLED : ST_LINKRESET;
            start($sformatf("PHY-06_%s_by_both_with_open_Active_requests",sn(s)));
            retrain[0]=1; tick(); retrain=0;
            for (int c=0;c<200 && !(open_req[0]==1 && open_req[1]==1 && open_sc[0]==1 && open_sc[1]==1);c++) tick();
            assert(sts[0]==ST_RETRAIN && sts[1]==ST_RETRAIN && open_sc[0]==1) else $fatal(1,"%s: setup",name);
            want='{default:s}; until_both(s,200); pass();
        end
        // The Adapter's clock is slow only after the answer was queued.
        for (int e=0;e<2;e++) begin
            start($sformatf("PHY-06_slow_clock_after_queued_answer_%0d",e));
            want='{default:ST_L1}; until_both(ST_L1); tick(20);
            want[1-e]=ST_DISABLED; allow[e]=0;
            for (int c=0;c<200 && !tx_v[e];c++) tick();
            repeat(30) begin tick(); assert(clk_req[e]) else $fatal(1,"%s: pl_clk_req dropped",name); end
            allow=3; until_both(ST_DISABLED,60); pass();
        end
        // PHY-07 a request without any answer ends in LinkError
        for (int t=0;t<5;t++) begin
            automatic int c0;
            start($sformatf("PHY-07_no_answer_to_%s",sn(targets[t])),0); drop[0]=1; want[0]=targets[t];
            for (int c=0;c<200 && log[0].size()==0;c++) tick();
            c0=cycle;
            for (int c=0;c<TMO+100 && sts[0]!=ST_LINKERROR;c++) tick();
            assert(sts[0]==ST_LINKERROR && cycle-c0>=TMO && cycle-c0<TMO+12 && sts[1]!=ST_LINKERROR)
                else $fatal(1,"%s: state %0d after %0d",name,sts[0],cycle-c0);
            drop=0; want='{default:ST_ACTIVE}; pass();
        end
        // Stall responses keep the request open.
        start("PHY-07_Stall_response_extends",0); drop[0]=1; want[0]=ST_LINKRESET;
        repeat(6) begin tick(TMO/2); inject(0,2,8'h09,16'hffff); end
        assert(sts[0]==ST_ACTIVE) else $fatal(1,"PHY-07 stall ignored");
        inject(0,2,8'h09); tick(8); assert(sts[0]==ST_LINKRESET) else $fatal(1,"PHY-07 answer after stall");
        drop=0; want[1]=ST_LINKRESET; tick(TMO/4); want='{default:ST_ACTIVE}; pass();
        // PHY-08 messages that are impossible in a state
        for (int k=0;k<9;k++) begin
            automatic logic [3:0] s; automatic logic [7:0] c,m;
            case (k)
                0: begin s=ST_LINKRESET; c=1; m=8'h0b; end  1: begin s=ST_LINKRESET; c=1; m=8'h04; end
                2: begin s=ST_DISABLED; c=1; m=8'h08; end   3: begin s=ST_L1; c=1; m=8'h0b; end
                4: begin s=ST_L2; c=1; m=8'h0b; end         5: begin s=ST_ACTIVE; c=1; m=8'h02; end
                6: begin s=ST_ACTIVE; c=2; m=8'h05; end     7: begin s=ST_ACTIVE; c=3; m=8'h01; end
                default: begin s=ST_ACTIVE; c=1; m=8'h00; end
            endcase
            start($sformatf("PHY-08_impossible_message_%0d",k),0); want='{default:s}; until_both(s); tick(20);
            inject(0,c,m); until_both(ST_LINKERROR,100);
            assert(remote==2'b10) else $fatal(1,"PHY-08 cause %b",remote);
            pass();
        end
        start("PHY-08_second_open_request",0); hold_active=3; retrain[0]=1; tick(); retrain=0; until_both(ST_RETRAIN);
        inject(0,1,8'h01); tick(2); inject(0,1,8'h01); until_both(ST_LINKERROR,100); pass();
        start("PHY-08_wrong_response",0); allow[1]=0; want[0]=ST_LINKRESET;
        for (int c=0;c<200 && log[0].size()==0;c++) tick();
        inject(0,2,8'h0c); tick(6); assert(sts[0]==ST_LINKERROR) else $fatal(1,"PHY-08 wrong response accepted"); allow=3; pass();
        start("PHY-08_unsolicited_response_ignored",0);
        for (int m=0;m<6;m++) begin
            automatic logic [7:0] u[6]='{1,2,4,9,11,12}; inject(0,2,u[m]); tick(4);
        end
        assert(sts[0]==ST_ACTIVE && log[0].size()==0) else $fatal(1,"PHY-08 reaction"); pass();
        // PHY-10 power-up at different times
        for (int e=0;e<2;e++) for (int d=1;d<80;d+=3) begin
            cold($sformatf("PHY-10_%0d_powers_up_%0d_clocks_late",e,d),1); enable[e]=0;
            repeat(d) begin tick(); assert(sts=='0 && inband==0) else $fatal(1,"%s: presence without a partner",name); end
            enable[e]=1; until_both(ST_ACTIVE,300); pass();
        end
        cold("PHY-10_powers_up_after_several_timeouts",1); enable[0]=0; tick(3*TMO+77);
        assert(inband==0 && tlog[1].size()>3*TMO/17-6 && tlog[1][$]=="OOR") else $fatal(1,"%s: %p",name,tlog[1]);
        enable[0]=1; until_both(ST_ACTIVE,300); pass();
        // PHY-11 one side loses power for a moment at every step of bring-up.
        begin
            automatic int worst=0;
            for (int e=0;e<2;e++) for (int d=1;d<90;d++) begin
                automatic int c0;
                cold($sformatf("PHY-11_power_glitch_at_%0d_after_%0d",e,d)); tick(d);
                enable[e]=0; tick(1+d%7); enable[e]=1; c0=cycle;
                tick(20); until_both(ST_ACTIVE,4*TMO); if (cycle-c0>worst) worst=cycle-c0; pass();
            end
            // Every restart is recognized from messages, without waiting for a timeout.
            assert(worst<TMO) else $fatal(1,"PHY-11: recovery took %0d clocks",worst);
            $display("INFO longest recovery from a power glitch: %0d clocks, timeout %0d",worst,TMO);
        end
        // PHY-12 a lost partner is found without seeing its state
        for (int e=0;e<2;e++) begin
            automatic int c0;
            start($sformatf("PHY-12_%0d_dies_in_Active",e),0); enable[e]=0; c0=cycle; until_state(1-e,ST_LINKERROR,40);
            assert(cycle-c0>=16 && cycle-c0<=24 && remote[1-e]==0) else $fatal(1,"%s: after %0d",name,cycle-c0);
            tick(); assert(inband==0) else $fatal(1,"%s: presence kept",name);
            enable=3; pass();
            start($sformatf("PHY-12_%0d_dies_in_Retrain",e),0); hold_active=3; retrain[0]=1; tick(); retrain=0; until_both(ST_RETRAIN);
            tick(60); enable[e]=0; c0=cycle; until_state(1-e,ST_LINKERROR,40);
            assert(cycle-c0<=24 && remote[1-e]==0) else $fatal(1,"%s: after %0d",name,cycle-c0);
            enable=3; pass();
            start($sformatf("PHY-12_%0d_dies_before_Active",e),0); rst_n=0; tick(4); hold_active=3; rst_n=1; tick(100);
            assert(inband==3) else $fatal(1,"%s: no presence",name);
            enable[e]=0; tick(24); assert(inband==0 && sts=='0) else $fatal(1,"%s: presence kept",name);
            enable=3; pass();
            // Asleep, nothing tells the partner; its wake-up request stays unanswered.
            start($sformatf("PHY-12_%0d_dies_in_L1_peer_wakes",e),0); want='{default:ST_L1}; until_both(ST_L1); tick(20);
            enable[e]=0; tick(TMO+100); assert(sts[1-e]==ST_L1) else $fatal(1,"%s: left L1",name);
            want[1-e]=ST_ACTIVE; until_state(1-e,ST_RETRAIN,20); c0=cycle; until_state(1-e,ST_LINKERROR,TMO+40);
            assert(cycle-c0>=TMO-10) else $fatal(1,"%s: after %0d",name,cycle-c0);
            enable=3; pass();
            start($sformatf("PHY-12_%0d_restarts_in_L1",e),0); want='{default:ST_L1}; until_both(ST_L1); tick(20);
            enable[e]=0; tick(5); enable[e]=1; until_state(1-e,ST_LINKERROR,60);
            assert(remote[1-e]==0) else $fatal(1,"%s: cause",name); pass();
            // L2 ends in Reset anyway: a restarted partner is a wake-up, not an error.
            start($sformatf("PHY-12_%0d_restarts_in_L2",e),0); want='{default:ST_L2}; until_both(ST_L2); tick(20); seen='{default:0};
            enable[e]=0; tick(5); enable[e]=1; until_state(1-e,ST_RESET,60); pass();
            assert(!seen[0][ST_LINKERROR] && !seen[1][ST_LINKERROR]) else $fatal(1,"%s: LinkError",name);
            // Restart so fast that the clock supervision cannot see it.
            start($sformatf("PHY-12_%0d_restarts_before_Active",e),0); rst_n=0; tick(4); hold_active=3; rst_n=1; tick(100);
            enable[e]=0; tick(); enable[e]=1; tick(15); hold_active=0; pass();
            assert(tlog[1-e].size()==19) else $fatal(1,"%s: did not train again: %s",name,tseq(1-e));
        end
        // PHY-13 the lower speed and width win
        for (int k=0;k<40;k++) begin
            automatic int s0=$urandom_range(5),s1=$urandom_range(5),w0=$urandom_range(6,1),w1=$urandom_range(6,1);
            cold($sformatf("PHY-13_speed_%0d_%0d_width_%0d_%0d",s0,s1,w0,w1),1); spd={3'(s1),3'(s0)}; wid={3'(w1),3'(w0)};
            until_both(ST_ACTIVE); tick(20); check_rate(s0<s1 ? s0 : s1,w0<w1 ? w0 : w1); pass();
        end
        // PHY-14 degrade on Retrain: exact messages, one speed step per pass
        for (int k=0;k<6;k++) begin
            automatic string x[2];
            automatic int s=k inside {1,3,4,5} ? (k==4 ? 2 : 0) : 1,w=k inside {2,3,5} ? 3 : 4,e=k%2;
            start($sformatf("PHY-14_degrade_%0d",k));
            if (k==4) begin spd='{default:3'd5}; rst_n=0; tick(4); rst_n=1; until_both(ST_ACTIVE); tick(20); tlog[0].delete(); tlog[1].delete(); end
            case (k)
                0: x='{2{"Req.Start1 Rsp.Start1 Req.Done Rsp.Done"}};
                1: begin spd[1]=0; x[1]="Req.Start2 Rsp.Start2 Req.Done Rsp.Done"; x[0]="Req.Start1 Rsp.Start2 Req.Done Rsp.Done"; end
                2: begin wid[0]=3; x[0]="Req.Start4 Rsp.Start4 Req.Width3 Rsp.Width Req.Done Rsp.Done";
                    x[1]="Req.Start1 Rsp.Start4 Req.Width4 Rsp.Width Req.Done Rsp.Done"; end
                // One side needs a lower speed, the other fewer lanes: speed first.
                3: begin spd[1]=0; wid[0]=3; x[0]="Req.Start4 Rsp.Start2 Req.Repair Req.Width3 Rsp.Width Req.Done Rsp.Done";
                    x[1]="Req.Start2 Rsp.Start2 Req.Done Rsp.Repair Req.Width4 Rsp.Width Req.Done Rsp.Done"; end
                4: begin spd[0]=2; x[0]="Req.Start2 Rsp.Start2 Req.Slower Req.Slower Req.Done Rsp.Done";
                    x[1]="Req.Start1 Rsp.Start2 Req.Done Rsp.Slower Req.Done Rsp.Slower Req.Done Rsp.Done"; end
                default: begin spd[1]=0; wid[1]=3; x[1]="Req.Start2 Rsp.Start2 Req.Repair Req.Width3 Rsp.Width Req.Done Rsp.Done";
                    x[0]="Req.Start1 Rsp.Start2 Req.Done Rsp.Repair Req.Width4 Rsp.Width Req.Done Rsp.Done"; end
            endcase
            retrain[e]=1; tick(); retrain=0; until_both(ST_RETRAIN); until_both(ST_ACTIVE); tick(20);
            for (int i=0;i<2;i++) expect_tlog(i,x[i]);
            check_rate(s,w);
            // Better lanes do not help until Reset; they do after it.
            spd='{default:3'd1}; wid='{default:3'd4}; retrain[0]=1; tick(); retrain=0; until_both(ST_RETRAIN); until_both(ST_ACTIVE); tick(20);
            check_rate(s<1 ? s : 1,w);
            want='{default:ST_LINKRESET}; until_both(ST_LINKRESET); want='{default:ST_ACTIVE}; until_both(ST_ACTIVE); tick(20);
            check_rate(1,4); pass();
        end
        // Different results of the same pass cross on the wire.
        for (int d=0;d<6;d++) begin
            cold($sformatf("PHY-14_crossing_results_%0d",d),1);
            for (int c=0;c<200 && !(tlog[0].size()==8 && tlog[1].size()==8);c++) tick();
            spd[0]=0; wid[1]=3;
            for (int c=0;c<100 && tlog[0].size()==8;c++) begin allow[1]=0; tick(); end
            tick(d); allow=3; until_both(ST_ACTIVE); tick(20); check_rate(0,3);
            assert(tlog[0][8]=="Req.Slower" && tlog[1][9]=="Rsp.Slower" && tlog[0][9]!="Rsp.Repair") else $fatal(1,"%s: %p %p",name,tlog[0],tlog[1]);
            pass();
        end
        // L1 exit checks the link again without the retrain exchange.
        start("PHY-14_degrade_on_L1_exit"); want='{default:ST_L1}; until_both(ST_L1); tick(20); wid[0]=2; want[0]=ST_ACTIVE;
        until_both(ST_ACTIVE); tick(20); check_rate(1,2);
        expect_tlog(0,"Req.Repair Req.Width2 Rsp.Width Req.Done Rsp.Done"); pass();
        // PHY-15 each training message lost once
        for (int e=0;e<2;e++) for (int k=0;k<10;k++) begin
            cold($sformatf("PHY-15_%0d_loses_training_message_%0d",e,k),1);
            for (int c=0;c<200 && tlog[e].size()<k;c++) tick();
            drop[e]=1; for (int c=0;c<200 && tlog[e].size()<=k;c++) tick(); drop=0;
            until_both(ST_ACTIVE,4*TMO); pass();
        end
        for (int e=0;e<2;e++) for (int k=0;k<4;k++) begin
            start($sformatf("PHY-15_%0d_loses_retrain_message_%0d",e,k),0); retrain[0]=1; tick(); retrain=0;
            for (int c=0;c<200 && tlog[e].size()<k;c++) tick();
            drop[e]=1; for (int c=0;c<200 && tlog[e].size()<=k;c++) tick(); drop=0;
            for (int c=0;c<2*TMO && !(seen[0][ST_LINKERROR] && seen[1][ST_LINKERROR]);c++) tick();
            assert(seen[0][ST_LINKERROR] && seen[1][ST_LINKERROR]) else $fatal(1,"%s: no LinkError",name); pass();
        end
        // PHY-16 wrong training messages. During bring-up: TRAINERROR handshake and
        // a new start, RDI stays in Reset. On a live link: LinkError.
        for (int k=0;k<6;k++) begin
            automatic int step=k inside {2,3} ? 6 : 4;
            automatic logic [127:0] m;
            case (k)
                0: m=ref_sb_packet(0,8'hba,8'h19,0,0,1);          // link speed done during PARAM
                1: m=ref_sb_packet(1,8'haa,8'h00,0,64'h205,1);    // wrong common speed
                2: m=ref_sb_packet(1,8'ha5,8'h00,0,64'h201,1);    // parameters twice
                3: m=ref_sb_packet(0,8'hc5,8'h01,1,0,1);          // retrain during bring-up
                4: m=ref_sb_packet(0,8'h95,8'h01,0,0,1);          // SBINIT done twice
                default: m=ref_sb_packet(0,8'he5,8'h00,0,0,1);    // TRAINERROR Entry req
            endcase
            cold($sformatf("PHY-16_wrong_message_in_bringup_%0d",k),1);
            for (int c=0;c<200 && tlog[0].size()<=step;c++) tick();
            inject_raw(0,m); until_both(ST_ACTIVE,4*TMO);
            assert(k==5 ? tlog[0][step+1]=="Rsp.TrainError" || tlog[0][step+2]=="Rsp.TrainError" :
                   tlog[0].size()>12 && tlog[1].size()>12) else $fatal(1,"%s: %s",name,tseq(0));
            if (k!=5) begin
                automatic int n[2]='{0,0};
                for (int e=0;e<2;e++) foreach (tlog[e][i]) if (tlog[e][i]==(e!=0 ? "Rsp.TrainError" : "Req.TrainError")) n[e]++;
                assert(n[0]==1 && n[1]==1) else $fatal(1,"%s: handshake %s / %s",name,tseq(0),tseq(1));
            end
            pass();
        end
        for (int k=0;k<5;k++) begin
            automatic logic [127:0] m;
            case (k)
                0: m=ref_sb_packet(0,8'h91,8'h00,1,0,1); 1: m=ref_sb_packet(0,8'h95,8'h01,0,0,1);
                2: m=ref_sb_packet(1,8'ha5,8'h00,0,64'h201,1); 3: m=ref_sb_packet(0,8'he5,8'h00,0,0,1);
                default: m=ref_sb_packet(0,8'h95,8'h07,0,0,1);    // not a training message
            endcase
            start($sformatf("PHY-16_wrong_message_in_Active_%0d",k),0); inject_raw(k%2,m); until_state(k%2,ST_LINKERROR,8);
            assert(remote[k%2]==0 && (k!=3 || tlog[1][$]=="Rsp.TrainError" || tx_v[1])) else $fatal(1,"%s: cause",name); pass();
        end
        start("PHY-16_late_training_responses_ignored");
        inject_raw(0,ref_sb_packet(0,8'h9a,8'h01,0,0,1)); inject_raw(0,ref_sb_packet(0,8'hb5,8'h19,0,0,1));
        inject_raw(0,ref_sb_packet(0,8'hea,8'h00,0,0,1)); tick(5); pass();
        // Stall responses to LINKSPEED done keep training open.
        cold("PHY-16_Stall_response_extends_training",1);
        for (int c=0;c<200 && tlog[1].size()<9;c++) tick();
        allow[1]=0;
        repeat(6) begin tick(TMO/2); inject_raw(0,ref_sb_packet(0,8'hb5,8'h19,16'hffff,0,1)); inject_raw(1,ref_sb_packet(0,8'hb5,8'h19,16'hffff,0,1)); end
        assert(sts=='0 && tlog[0].size()==10) else $fatal(1,"%s: %s / %s",name,tseq(0),tseq(1)); allow=3; until_both(ST_ACTIVE,100); pass();
        // PHY-17 random power cuts, lost training messages, and sideband pauses:
        // whatever happened, the link comes up again by itself. (A lost Active
        // request in Reset is not covered: the PHY waits for a slow Adapter there.)
        for (int r=0;r<40;r++) begin
            cold($sformatf("PHY-17_random_faults_%0d",r)); drop_training=1;
            repeat(60) begin
                automatic int k=$urandom_range(9);
                if (k<3) enable[k%2]=0; else if (k<5) drop[k%2]=1; else if (k==5) retrain=2'($urandom);
                else if (k==6) want='{default:targets[$urandom_range(4)]}; else if (k==7) begin spd[0]=3'($urandom_range(5)); wid[1]=3'($urandom_range(6,1)); end
                tick($urandom_range(12,1)); enable=3; drop=0; retrain=0;
                repeat($urandom_range(60)) begin allow=r%2==0 ? 2'b11 : 2'($urandom); tick(); end
                want='{default:ST_ACTIVE};
            end
            allow=3; tick(6*TMO); until_both(ST_ACTIVE,TMO); tick(40); assert(spd_o[0]==spd_o[1] && wid_o[0]==wid_o[1]) else $fatal(1,"%s: unequal result",name);
            drop_training=0; pass();
        end
        // PHY-09 seeded: random targets, delays, sideband pauses, local retrains
        for (int r=0;r<40;r++) begin
            start($sformatf("PHY-09_random_%0d",r)); random_delay=2'($urandom); 
            for (int i=0;i<150;i++) begin
                for (int e=0;e<2;e++) if ($urandom_range(2)==0) begin
                    automatic int k=$urandom_range(9);
                    want[e]=k<4 ? ST_ACTIVE : k<9 ? targets[k-4] : want[1-e];
                end
                if ($urandom_range(6)==0) want='{default:$urandom_range(1)!=0 ? ST_L1 : ST_L2};
                repeat($urandom_range(40)) begin
                    tick(); allow=r%2==0 ? 2'b11 : 2'($urandom); retrain=$urandom_range(40)==0 ? 2'($urandom) : 2'b0;
                    for (int e=0;e<2;e++) if (sts[e]==ST_RETRAIN && want[e]==ST_RETRAIN) want[e]=ST_ACTIVE;
                end
            end
            retrain=0; pass();
        end
        begin
            automatic string c=""; automatic int n=0;
            for (int f=0;f<16;f++) for (int t=0;t<16;t++) if (n_trans[f][t]>0) begin
                n++; c={c,$sformatf(" %0d>%0d:%0d",f,t,n_trans[f][t])}; end
            $display("COVERAGE phy transitions (%0d):%s",n,c);
        end
        $display("PHY SUMMARY: %0d cases passed, seed=%0d",cases,seed); $finish;
    end
    initial begin #100000000; $fatal(1,"PHY test timeout in %s",name); end
endmodule
