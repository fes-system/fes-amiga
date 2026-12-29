#include "Vtop.h"
#include "verilated.h"
#include <cstdio>
#include <vector>
int main(int c,char**v){Vtop t;FILE*f=fopen(v[1],"rb");std::vector<unsigned char>b(1<<20);size_t n=fread(b.data(),1,b.size(),f);
 t.rst=1;t.eval();for(size_t i=0;i<n;i+=2){unsigned a=0x3000000+i; // chip bytes 0..64M, A25:0 of 07000000
  unsigned row=a>>13&0x1FFF,bank=a>>11&3,col=a>>1&0x3FF;t.load_a=bank<<23|row<<10|col;t.load_d=b[i]<<8|b[i+1];t.load=1;t.eval();t.load=0;t.eval();}
 // 6 units per clk: clk3 every 2, cpu_clk every 3
 unsigned long long k=0,st[16]={},cyc=0;bool pw=0;int fin=0;
 for(;;k++){int p=k%12;t.clk3=(p%4)<2;t.cpu_clk=(p%6)<3;t.clk=p<6;if(k==200)t.rst=0;t.eval();if(p==0)cyc++;
  if(p==0&&t.wr&&!pw){unsigned a=t.wa,d=t.wd;if(a==0xBFE000){int i=d&15;if((d>>8)==1)st[i]=cyc;else printf("%d clocks %llu ",i,cyc-st[i]);}else if(a==0xBFE004)printf("sum %08x\n",d);else if(a==0xBFE008){printf("end %llu\n",cyc);return 0;}fflush(stdout);}
  if(p==0)pw=t.wr;if(t.halted&&t.up&&k>1e6){puts("halted");return 1;}}}
