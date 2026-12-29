import struct,sys
from unicorn import *; from unicorn.m68k_const import *
import subprocess
img,tr,limit=sys.argv[1],sys.argv[2],int(sys.argv[3])
u=Uc(UC_ARCH_M68K,UC_MODE_BIG_ENDIAN); u.ctl_set_cpu_model(UC_CPU_M68K_M68040)
u.mem_map(0x7000000,0x1000000); u.mem_map(0xBFE000,0x1000); u.mem_write(0x7000000,open(img,'rb').read())
u.reg_write(UC_M68K_REG_SR,0x2700)
f=open(tr,'rb').read(); n=len(f)//68; k=[0]; prev=[None]
R=[UC_M68K_REG_D0+i for i in range(8)]+[UC_M68K_REG_A0+i for i in range(8)]
def code(uc,a,s,d):
    if prev[0] is not None:
        i=k[0]; rec=struct.unpack_from('<17I',f,i*68); want=[uc.reg_read(r)&0xffffffff for r in R]
        bad=[(j,hex(rec[1+j]),hex(want[j])) for j in range(16) if rec[1+j]!=want[j]]
        if i>5 and (bad or not 0<rec[0]-prev[0][0]<=22):
            print('differs at',i,'pc %x size %d rtl next %x'%(prev[0][0],prev[0][1],rec[0]),bad); uc.emu_stop(); prev[0]=None; k[0]=-1; return
        k[0]+=1
        if k[0]>=min(n,limit): uc.emu_stop(); return
    prev[0]=(a,s)
u.hook_add(UC_HOOK_CODE,code)
u.reg_write(UC_M68K_REG_A7,0x7F00000); u.reg_write(UC_M68K_REG_D0,0x3111)
# the first three instructions are taken as done; the trace starts with them
f=f[3*68:]; n-=3
u.emu_start(0x7000010,0x7ffffff)
print('compared',k[0])
