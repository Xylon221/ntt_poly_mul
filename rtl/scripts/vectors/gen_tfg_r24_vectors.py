#!/usr/bin/env python3
import argparse, random
from pathlib import Path

def find_psi(q,n):
    if (q-1)%(2*n): raise SystemExit(f'Q={q} must be 1 mod {2*n}')
    # For CKKS-size 60-bit primes, brute-force psi directly is too slow.
    # Find a primitive generator g of F_q*, then psi=g^((q-1)/(2N)).
    try:
        import sympy as sp
        factors=list(sp.factorint(q-1).keys())
        for g in range(2,10000):
            if all(pow(g,(q-1)//f,q)!=1 for f in factors):
                psi=pow(g,(q-1)//(2*n),q)
                if pow(psi,2*n,q)==1 and pow(psi,n,q)==q-1: return psi
    except Exception:
        pass
    for psi in range(2,min(q,1000000)):
        if pow(psi,2*n,q)==1 and pow(psi,n,q)==q-1: return psi
    raise SystemExit('no primitive 2N root')

def params(q,n,w):
    R=1<<w
    if q>=R: raise SystemExit('Q does not fit WIDTH')
    mu=pow(-q,-1,R); r=R%q; r2=R*R%q
    psi=find_psi(q,n); psi_i=pow(psi,-1,q); om=psi*psi%q; om_i=pow(om,-1,q)
    tm=lambda x:x*r%q
    log=n.bit_length()-1
    fwd=[tm(pow(om,1<<s,q)) for s in range(log)]
    inv=[tm(pow(om_i,1<<s,q)) for s in range(log)]
    def mm(a,b):
        t=a*b; m=((t&(R-1))*mu)&(R-1); u=(t+m*q)>>w; return u-q if u>=q else u
    w2=[]; st2=[]
    for i in range(log>>1):
        s=2*i; v=r
        for _ in range(n>>(s+2)): v=mm(v,fwd[s])
        w2.append(v); st2.append(fwd[s+1])
    return dict(Q=q,N=n,LOGN=log,WIDTH=w,MU=mu,R=r,R2=r2,PSI=psi,PSI_INV=psi_i,OMEGA=om,OMEGA_INV=om_i,PSI_M=tm(psi),PSI_INV_M=tm(psi_i),OMEGA_M=tm(om),OMEGA_INV_M=tm(om_i),N_INV=pow(n,-1,q),FWD=fwd,INV=inv,W2=w2,ST2=st2,mm=mm)

def madd(a,b,q):
    x=a+b; return x-q if x>=q else x

def msub(a,b,q): return a-b if a>=b else a+q-b

def poly(a,b,p):
    q,n,w,mu=p['Q'],p['N'],p['WIDTH'],p['MU']; mm=p['mm']
    def dif(x,i,j,tw):
        A=x[i]; B=x[j]; x[i]=madd(A,B,q); x[j]=mm(msub(A,B,q),tw)
    def dit(x,i,j,tw):
        A=x[i]; B=x[j]; t=mm(B,tw); x[i]=madd(A,t,q); x[j]=msub(A,t,q)
    tw=p['R2']; A=[]; B=[]
    for i in range(n):
        A.append(mm(a[i]%q,tw)); B.append(mm(b[i]%q,tw)); tw=mm(tw,p['PSI_M'])
    def fwd(x):
        x=list(x); stride=n>>1; st=0
        while st<p['LOGN']:
            if st<p['LOGN']-1:
                idx=st>>1; sub=stride>>1
                for g in range(1<<(2*idx)):
                    base=g*(stride<<1); w1=p['R']; w2=p['W2'][idx]; w3=p['R']
                    for off in range(sub):
                        a0=base+off; a1=a0+sub; a2=a0+stride; a3=a2+sub
                        dif(x,a0,a2,w1); dif(x,a1,a3,w2); dif(x,a0,a1,w3); dif(x,a2,a3,w3)
                        if off+1<sub: w1=mm(w1,p['FWD'][st]); w2=mm(w2,p['FWD'][st]); w3=mm(w3,p['ST2'][idx])
                stride >>= 2; st += 2
            else:
                for g in range(1<<st):
                    base=g*(stride<<1); tw=p['R']
                    for off in range(stride):
                        dif(x,base+off,base+off+stride,tw)
                        if off+1<stride: tw=mm(tw,p['FWD'][st])
                stride >>= 1; st += 1
        return x
    A=fwd(A); B=fwd(B); C=[mm(A[i],B[i]) for i in range(n)]
    x=C; stride=1
    for s in range(p['LOGN']):
        step=p['INV'][p['LOGN']-1-s]
        for g in range(n//(2*stride)):
            base=g*(stride<<1); tw=p['R']
            for off in range(stride):
                dit(x,base+off,base+off+stride,tw)
                if off+1<stride: tw=mm(tw,step)
        stride <<= 1
    out=[]; tw=p['N_INV']
    for i in range(n): out.append(mm(x[i],tw)); tw=mm(tw,p['PSI_INV_M'])
    return out

def naive(a,b,q,n):
    c=[0]*n
    for i,x in enumerate(a):
        for j,y in enumerate(b):
            k=i+j
            if k<n: c[k]=(c[k]+x*y)%q
            else: c[k-n]=(c[k-n]-x*y)%q
    return [x%q for x in c]

def wh(path, vals, w):
    d=max(4,(w+3)//4)
    Path(path).write_text(''.join(f'{v:0{d}x}\n' for v in vals))

def stored_twiddles(p):
    n=p['N']; mm=p['mm']; values=[]
    def append_sequence(first,step,count):
        value=first
        for _ in range(count):
            values.append(value)
            value=mm(value,step)
    append_sequence(p['R2'],p['PSI_M'],n)
    for stage in range(p['LOGN']):
        append_sequence(p['R'],p['FWD'][stage],n>>(stage+1))
    for stage in range(p['LOGN']):
        append_sequence(p['R'],p['INV'][p['LOGN']-1-stage],1<<stage)
    append_sequence(p['N_INV'],p['PSI_INV_M'],n)
    assert len(values)==4*n-2
    return values

def write_tb(path,p,a,b,c,rom,seed,enable_2n_storage,enable_activity_gating,enable_mm_sharing,enable_r24_forward,use_stored_twiddle,share_tfg_mm,vcd,gate_level,xsim_saif_stop):
    n=p['N']; log=p['LOGN']; w=p['WIDTH']; nr4=log>>1
    a = Path(a).as_posix()
    b = Path(b).as_posix()
    c = Path(c).as_posix()
    rom = Path(rom).as_posix()
    vcd_setup = ''
    vcd_start = ''
    vcd_stop = ''
    if vcd:
        vcd_path = Path(vcd).resolve().as_posix()
        vcd_setup = f'$dumpfile("{vcd_path}");'
        vcd_start = '$dumpvars(0,uut);'
        vcd_stop = '$dumpoff;'
    if gate_level:
        uut_decl = 'mont_ntt_top_tfg_r24 uut'
        reset_cycles = 25
    else:
        uut_decl = f'mont_ntt_top_tfg_r24 #(.N(N),.WIDTH(WIDTH),.LOGN(LOGN),.ENABLE_2N_STORAGE({enable_2n_storage}),.ENABLE_ACTIVITY_GATING({enable_activity_gating}),.ENABLE_MM_SHARING({enable_mm_sharing}),.ENABLE_R24_FORWARD({enable_r24_forward}),.USE_STORED_TWIDDLE({use_stored_twiddle}),.SHARE_TFG_MM({share_tfg_mm}),.TWIDDLE_ROM_FILE("{rom}")) uut'
        reset_cycles = 5
    activity_stop = '$stop;' if xsim_saif_stop else ''
    steps=[]
    for i,v in enumerate(p['FWD']): steps.append(f"            @(negedge clk); step_addr={i}; step_wdata={w}'d{v}; step_we=1;")
    for i,v in enumerate(p['INV']): steps.append(f"            @(negedge clk); step_addr={log+i}; step_wdata={w}'d{v}; step_we=1;")
    for i,v in enumerate(p['W2']): steps.append(f"            @(negedge clk); step_addr={2*log+i}; step_wdata={w}'d{v}; step_we=1;")
    for i,v in enumerate(p['ST2']): steps.append(f"            @(negedge clk); step_addr={2*log+nr4+i}; step_wdata={w}'d{v}; step_we=1;")
    body='\n'.join(steps)
    Path(path).write_text(f'''`timescale 1ns / 1ps
module tb_mont_ntt{n}_tfg_r24_auto;
    localparam N={n}, LOGN={log}, WIDTH={w}, MEM_AW=LOGN+2;
    localparam [WIDTH-1:0] Q_VAL={w}'d{p['Q']};
    localparam [WIDTH-1:0] MU_VAL={w}'d{p['MU']};
    reg clk,rst_n,start,host_we,step_we; wire done,busy; wire [3:0] debug_phase;
    reg [MEM_AW-1:0] host_addr; reg [WIDTH-1:0] host_wdata; wire [WIDTH-1:0] host_rdata;
    reg [2:0] dbg_stop; reg [WIDTH-1:0] tw_base_R2,tw_base_R,tw_step_psi,tw_step_psi_inv,tw_step_omega,tw_step_omega_inv,tw_n_inv;
    reg [LOGN:0] step_addr; reg [WIDTH-1:0] step_wdata; reg [WIDTH-1:0] tv_a[0:N-1],tv_b[0:N-1],tv_exp[0:N-1]; integer i,errors,cycle_cnt; integer phase_cycles[0:15];
    {uut_decl}(.clk(clk),.rst_n(rst_n),.start(start),.done(done),.busy(busy),.debug_phase(debug_phase),.host_addr(host_addr),.host_wdata(host_wdata),.host_we(host_we),.host_rdata(host_rdata),.param_Q(Q_VAL),.param_MU(MU_VAL),.debug_stop(dbg_stop),.tw_base_R2(tw_base_R2),.tw_base_R(tw_base_R),.tw_step_psi(tw_step_psi),.tw_step_psi_inv(tw_step_psi_inv),.tw_step_omega(tw_step_omega),.tw_step_omega_inv(tw_step_omega_inv),.tw_n_inv(tw_n_inv),.step_addr(step_addr),.step_wdata(step_wdata),.step_we(step_we));
    always #2.5 clk=~clk; always @(posedge clk) if(busy||start) begin cycle_cnt<=cycle_cnt+1; phase_cycles[debug_phase]<=phase_cycles[debug_phase]+1; end
    task load_steps; begin
{body}
            @(negedge clk); step_we=0; end endtask
    initial begin
        clk=0; rst_n=0; start=0; host_we=0; step_we=0; dbg_stop=0; host_addr=0; host_wdata=0; step_addr=0; step_wdata=0; errors=0; cycle_cnt=0; for(i=0;i<16;i=i+1) phase_cycles[i]=0; {vcd_setup}
        tw_base_R2={w}'d{p['R2']}; tw_base_R={w}'d{p['R']}; tw_step_psi={w}'d{p['PSI_M']}; tw_step_psi_inv={w}'d{p['PSI_INV_M']}; tw_step_omega={w}'d{p['OMEGA_M']}; tw_step_omega_inv={w}'d{p['OMEGA_INV_M']}; tw_n_inv={w}'d{p['N_INV']};
        $readmemh("{a}",tv_a); $readmemh("{b}",tv_b); $readmemh("{c}",tv_exp);
        repeat({reset_cycles}) @(posedge clk); rst_n=1; repeat(2) @(posedge clk); load_steps();
        for(i=0;i<N;i=i+1) begin @(negedge clk); host_addr=i; host_wdata=tv_a[i]; host_we=1; end
        for(i=0;i<N;i=i+1) begin @(negedge clk); host_addr=N+i; host_wdata=tv_b[i]; host_we=1; end
        @(negedge clk); host_we=0; $display("=== TFG_R24 auto N=%0d Q=%0d seed={seed} ===",N,Q_VAL); @(negedge clk); {activity_stop} {vcd_start} start=1; @(negedge clk); start=0; wait(done); {vcd_stop} $display("Done! Cycles: %0d",cycle_cnt); $display("PHASE_CYCLES INIT=%0d TWIST_A=%0d TWIST_B=%0d NTT=%0d PW=%0d POST=%0d",phase_cycles[9],phase_cycles[1],phase_cycles[2],phase_cycles[3],phase_cycles[5],phase_cycles[7]);
        for(i=0;i<N;i=i+1) begin host_addr=2*N+i; host_we=0; @(posedge clk); @(posedge clk); @(negedge clk); if(host_rdata!==tv_exp[i]) begin if(errors<20) $display("  FAIL C[%0d]: got %0d exp %0d",i,host_rdata,tv_exp[i]); errors=errors+1; end end
        if(errors==0) begin
            $display("RESULT status=PASS N=%0d Q=%0d WIDTH=%0d SEED={seed} CYCLES=%0d ERRORS=0",N,Q_VAL,WIDTH,cycle_cnt);
            $display("=== TFG_R24_AUTO N=%0d ALL PASS ===",N);
            $finish;
        end else begin
            $display("RESULT status=FAIL N=%0d Q=%0d WIDTH=%0d SEED={seed} CYCLES=%0d ERRORS=%0d",N,Q_VAL,WIDTH,cycle_cnt,errors);
            $fatal(1,"TFG_R24_AUTO coefficient mismatch");
        end
    end
    initial begin #{max(2000000,n*log*3000)}; $display("RESULT status=TIMEOUT N=%0d Q=%0d WIDTH=%0d SEED={seed}",N,Q_VAL,WIDTH); $fatal(1,"TFG_R24_AUTO timeout"); end
endmodule
''')

def main():
    ap=argparse.ArgumentParser(); ap.add_argument('--N',type=int,required=True); ap.add_argument('--Q',type=int,required=True); ap.add_argument('--width',type=int,default=64); ap.add_argument('--seed',type=int,default=42); ap.add_argument('--out',default='rtl/sim/tfg_r24'); ap.add_argument('--emit-tb',action='store_true'); ap.add_argument('--skip-naive',action='store_true'); ap.add_argument('--enable-2n-storage',type=int,choices=(0,1),default=1); ap.add_argument('--enable-activity-gating',type=int,choices=(0,1),default=1); ap.add_argument('--enable-mm-sharing',type=int,choices=(0,1),default=1); ap.add_argument('--enable-r24-forward',type=int,choices=(0,1),default=1); ap.add_argument('--use-stored-twiddle',type=int,choices=(0,1),default=0); ap.add_argument('--share-tfg-mm',type=int,choices=(0,1),default=0); ap.add_argument('--vcd',help='dump UUT activity only from start through done'); ap.add_argument('--gate-level',action='store_true',help='instantiate the fixed synthesized top without parameter overrides'); ap.add_argument('--xsim-saif-stop',action='store_true',help='pause after loading so XSim can start the SAIF window')
    a=ap.parse_args(); out=Path(a.out); out.mkdir(parents=True,exist_ok=True); p=params(a.Q,a.N,a.width); random.seed(a.seed); A=[random.randrange(a.Q) for _ in range(a.N)]; B=[random.randrange(a.Q) for _ in range(a.N)]; C=poly(A,B,p)
    if a.N<=1024 and not a.skip_naive:
        assert C==naive(A,B,a.Q,a.N)
    stem=f'tfg_r24_N{a.N}_Q{a.Q}_seed{a.seed}'; af=out/f'{stem}_a.hex'; bf=out/f'{stem}_b.hex'; cf=out/f'{stem}_c.hex'; rf=out/f'{stem}_stored_twiddle.hex'; wh(af,A,a.width); wh(bf,B,a.width); wh(cf,C,a.width); wh(rf,stored_twiddles(p),a.width)
    pf=out/f'{stem}_params.txt'; pf.write_text('\n'.join([f"Q={p['Q']}",f"N={p['N']}",f"LOGN={p['LOGN']}",f"WIDTH={p['WIDTH']}",f"MU={p['MU']}",f"R_MOD={p['R']}",f"R2_MOD={p['R2']}",f"PSI={p['PSI']}",f"OMEGA={p['OMEGA']}",f"PSI_MONT={p['PSI_M']}",f"PSI_INV_MONT={p['PSI_INV_M']}",f"N_INV={p['N_INV']}","FWD="+','.join(map(str,p['FWD'])),"INV="+','.join(map(str,p['INV'])),"R4_W2_INIT="+','.join(map(str,p['W2'])),"R4_STEP2="+','.join(map(str,p['ST2']))])+'\n')
    if a.emit_tb: write_tb(out/f'tb_mont_ntt{a.N}_tfg_r24_auto.v',p,af.resolve(),bf.resolve(),cf.resolve(),rf.resolve(),a.seed,a.enable_2n_storage,a.enable_activity_gating,a.enable_mm_sharing,a.enable_r24_forward,a.use_stored_twiddle,a.share_tfg_mm,a.vcd,a.gate_level,a.xsim_saif_stop)
    print(f'Generated {stem}: LOGN={p["LOGN"]} WIDTH={p["WIDTH"]} psi={p["PSI"]} omega={p["OMEGA"]}')
if __name__=='__main__': main()
