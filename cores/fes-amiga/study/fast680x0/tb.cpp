// Runs a program at 07000000 on the trial pipeline with a model of the memory behind its caches.
// tb image.bin [--lat N] [--beat N] [--l2 KB --l2lat N] [--mhz F] [--trace file]
#include "Vtrial_core.h"
#include "verilated.h"
#include "Vtrial_core___024root.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include <deque>
#include <string>
typedef unsigned long long u64;
std::vector<unsigned char> mem(1<<24); 
int lat=20,beat=1,l2kb=0,l2lat=8; double mhz=150; u64 cyc=0,busyto=0,lim=~0ull;
std::vector<unsigned> l2tag; std::vector<char> l2v,l2d; u64 l2miss=0,l2ref=0;
u64 dram(u64 now){u64 s=now>busyto?now:busyto;busyto=s+4*beat;return s+lat;}   // first of 4 beats; the channel is busy for the burst
u64 access(unsigned line,bool we,u64 now,int&gap){
  gap=beat; if(!l2kb)return dram(now);
  unsigned sets=l2kb*1024/32,i=line%sets; l2ref++; gap=1;
  if(l2v[i]&&l2tag[i]==line){if(we)l2d[i]=1;return now+l2lat;}
  l2miss++; u64 r=now+l2lat; if(!we){r=dram(now+l2lat/2);gap=beat;} if(l2v[i]&&l2d[i])dram(now); l2v[i]=1;l2d[i]=we;l2tag[i]=line;return r;}
u64 rd64(unsigned a){u64 r=0;for(int i=0;i<8;i++)r=r<<8|mem[(a+i)&0xFFFFFF];return r;}
int main(int c,char**v){Vtrial_core t;FILE*f=fopen(v[1],"rb");fread(mem.data(),1,mem.size(),f);FILE*tr=0;
 for(int i=2;i<c;i++){std::string s=v[i];if(s=="--lat")lat=atoi(v[++i]);else if(s=="--beat")beat=atoi(v[++i]);else if(s=="--l2")l2kb=atoi(v[++i]);else if(s=="--l2lat")l2lat=atoi(v[++i]);else if(s=="--mhz")mhz=atof(v[++i]);else if(s=="--limit")lim=atoll(v[++i]);else if(s=="--trace")tr=fopen(v[++i],"w");}
 if(l2kb){int n=l2kb*32;l2tag.resize(n);l2v.resize(n);l2d.resize(n);}
 struct R{u64 at;u64 d;};std::deque<R> iq,dq;u64 ret=0,st[16]={},sr[16]={},ev[4]={},se[16][4]={};
 t.rst=1;u64 idle=0;bool pend=0;unsigned fall=0;
 for(;;cyc++){
  if(cyc==20)t.rst=0;
  t.clk=0;t.i_ack=1;t.d_ack=1;
  t.i_valid=0;t.d_valid=0;
  if(iq.size()&&iq.front().at<=cyc){t.i_valid=1;t.i_data=iq.front().d;iq.pop_front();}
  if(dq.size()&&dq.front().at<=cyc){t.d_valid=1;t.d_data=dq.front().d;dq.pop_front();}
  t.eval();
  if(!t.rst){
   if(t.i_req){int g;u64 a=access(t.i_addr,0,cyc,g);for(int k=0;k<4;k++)iq.push_back({a+k*g,rd64(t.i_addr*32+k*8)});}
   if(t.d_req){int g;u64 a=access(t.d_addr,t.d_we,cyc,g);if(t.d_we){for(int k=0;k<8;k++){unsigned w=t.d_wdata[7-k];for(int j=0;j<4;j++)mem[(t.d_addr*32+k*4+j)&0xFFFFFF]=w>>(24-8*j);}}
     else for(int k=0;k<4;k++)dq.push_back({a+k*g,rd64(t.d_addr*32+k*8)});}
   if(t.retired){ret++;idle=0;pend=1;fall=t.rootp->trial_core__DOT__sim_fall;}else if(++idle>5000){printf("stuck at cycle %llu after %llu instructions\n",cyc,ret);return 1;}
   for(int k=0;k<4;k++)ev[k]+=t.events>>k&1;
   if(t.io_we){unsigned a=t.io_addr,d=t.io_data;
    if(a==0xBFE000){int i=d&15;if(d>>8==1){st[i]=cyc;sr[i]=ret;memcpy(se[i],ev,sizeof ev);}else{u64 n=cyc-st[i],q=ret-sr[i];
      printf("%d clocks %8llu instr %7llu CPI %.2f us %.0f | confl %.2f flush %.4f rr %.2f miss %.2f\n",i,n,q,(double)n/q,n/mhz,(ev[0]-se[i][0])/(double)q,(ev[1]-se[i][1])/(double)q,(ev[2]-se[i][2])/(double)q,(ev[3]-se[i][3])/(double)q);}}
    else if(a==0xBFE004)printf("sum %08x\n",d);else if(a==0xBFE008){printf("end %llu, %llu instructions, CPI %.3f\n",cyc,ret,(double)cyc/ret);if(l2kb)printf("L2 %llu of %llu missed\n",l2miss,l2ref);return 0;}}
   if(t.halted){printf("halted at cycle %llu after %llu instructions\n",cyc,ret);return 1;}
  }
  t.clk=1;t.eval();if(pend&&tr){fwrite(&fall,4,1,tr);for(int i=0;i<16;i++)fwrite(&t.rootp->trial_core__DOT__gr[i],4,1,tr);if(ret>=lim){fclose(tr);return 0;}}pend=0;}}
