// Integer kernels for comparing 68k pipelines. Freestanding; each reports a checksum.
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32; typedef int s32; typedef short s16;
#define MARK (*(volatile u32*)0x00BFE000)
#define SUM  (*(volatile u32*)0x00BFE004)
#define BUF ((u8*)0x07100000)
#define NI __attribute__((noinline))
void *memcpy(void*d,const void*s,unsigned n){u32*a=d;const u32*b=s;while(n>=4){*a++=*b++;n-=4;}u8*c=(u8*)a;const u8*e=(u8*)b;while(n--)*c++=*e++;return d;}
static NI int str_cmp(const char*a,const char*b){while(*a&&*a==*b){a++;b++;}return *(u8*)a-*(u8*)b;}
static NI char*str_cpy(char*d,const char*s){char*r=d;while((*d++=*s++));return r;}
static u32 seed;static u32 rnd(void){seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;return seed;}
// ---- Dhrystone 2.1, retyped ----
typedef enum{I1,I2,I3,I4,I5}En;
typedef struct rec{struct rec*p;En d;union{struct{En e;int i;char s[31];}v1;}v;}Rec;
static Rec *Pg,*Nx,R1,R2;static int Int_Glob,Bool_Glob;static char C1,C2;static int A1[50],A2[50][50];
static NI En Func_1(char a,char b){char l=a,m=l;if(m!=b)return I1;C1=l;return I2;}
static NI int Func_2(char*a,char*b){int i=2;char c='A';while(i<=2)if(Func_1(a[i],b[i+1])==I1){c='A';i++;}
 if(c>='W'&&c<'Z')i=7;if(c=='R')return 1;if(str_cmp(a,b)>0){i+=7;Int_Glob=i;return 1;}return 0;}
static NI int Func_3(En e){En l=e;return l==I3;}
static NI void Proc_7(int a,int b,int*c){*c=a+2+b;}
static NI void Proc_6(En v,En*r){*r=v;if(!Func_3(v))*r=I4;switch(v){case I1:*r=I1;break;case I2:*r=Int_Glob>100?I1:I4;break;case I3:*r=I2;break;case I4:break;case I5:*r=I3;}}
static NI void Proc_3(Rec**r){if(Pg)*r=Pg->p;Proc_7(10,Int_Glob,&Pg->v.v1.i);}
static NI void Proc_1(Rec*q){Rec*n=q->p;*q->p=*Pg;q->v.v1.i=5;n->v.v1.i=q->v.v1.i;n->p=q->p;Proc_3(&n->p);
 if(n->d==I1){n->v.v1.i=6;Proc_6(q->v.v1.e,&n->v.v1.e);n->p=Pg->p;Proc_7(n->v.v1.i,10,&n->v.v1.i);}else*q=*q->p;}
static NI void Proc_2(int*r){int l=*r+10;En e=I2;do if(C1=='A'){l--;*r=l-Int_Glob;e=I1;}while(e!=I1);}
static NI void Proc_4(void){int b=C1=='A';b=b|Bool_Glob;C2='B';}
static NI void Proc_5(void){C1='A';Bool_Glob=0;}
static NI void Proc_8(int*a,int b[][50],int c,int d){int i=c+5,k;a[i]=d;a[i+1]=a[i];a[i+30]=i;for(k=i;k<=i+1;k++)b[i][k]=i;b[i][i-1]++;b[i+20][i]=a[i];Int_Glob=5;}
#define DHRY 300
static NI u32 dhry(void){int a,b=0,c=0,n;char k;En e;char s1[31],s2[31];Nx=&R1;Pg=&R2;Pg->p=Nx;Pg->d=I1;Pg->v.v1.e=I3;Pg->v.v1.i=40;
 str_cpy(Pg->v.v1.s,"DHRYSTONE PROGRAM, SOME STRING");str_cpy(s1,"DHRYSTONE PROGRAM, 1'ST STRING");A2[8][7]=10;
 for(n=1;n<=DHRY;n++){Proc_5();Proc_4();a=2;b=3;str_cpy(s2,"DHRYSTONE PROGRAM, 2'ND STRING");e=I2;Bool_Glob=!Func_2(s1,s2);
  while(a<b){c=5*a-b;Proc_7(a,b,&c);a++;}Proc_8(A1,A2,a,c);Proc_1(Pg);
  for(k='A';k<=C2;k++)if(e==Func_1(k,'C')){Proc_6(I1,&e);str_cpy(s2,"DHRYSTONE PROGRAM, 3'RD STRING");b=n;Int_Glob=n;}
  b=b*a;a=b/c;b=7*(b-c)-a;Proc_2(&a);}
 return a+b*3+c*5+Int_Glob*7+A1[8]+A2[8][7]+Pg->v.v1.i+Nx->v.v1.i+s2[13];}
// ---- the rest ----
static NI void sort(s32*a,int l,int h){while(l<h){s32 p=a[(l+h)>>1];int i=l,j=h;while(i<=j){while(a[i]<p)i++;while(a[j]>p)j--;if(i<=j){s32 t=a[i];a[i]=a[j];a[j]=t;i++;j--;}}if(j-l<h-i){sort(a,l,j);l=i;}else{sort(a,i,h);h=j;}}}
static NI u32 qs(void){s32*a=(s32*)BUF;u32 s=0;int i;for(i=0;i<2000;i++)a[i]=(s32)rnd()>>4;MARK=0x102;sort(a,0,1999);MARK=0x202;for(i=1;i<2000;i++){s=s*3+a[i];if(a[i]<a[i-1])s^=1<<i%31;}return s;}
static u32 crct[256];
static NI u32 crc(void){u32 c,i,j;for(i=0;i<256;i++){c=i;for(j=0;j<8;j++)c=c&1?0xEDB88320u^(c>>1):c>>1;crct[i]=c;}
 u8*p=BUF;for(i=0;i<16384;i++)((u32*)p)[i]=i*0x9E3779B1u;MARK=0x103;c=~0u;for(i=0;i<32768;i++)c=crct[(c^*p++)&255]^(c>>8);MARK=0x203;return ~c;}
static NI u32 copy(void){memcpy(BUF+0x40000,BUF,65536);return *(u32*)(BUF+0x4FFFC);}
// Chunky to planar, 32 pixels to 8 planes at a time, as games on fast processors do it.
#define SW(a,b,n,m) {u32 t=((a>>n)^b)&m;b^=t;a^=t<<n;}
static NI u32 c2p(void){u32*s=(u32*)BUF,*d=(u32*)(BUF+0x20000);int n;for(n=0;n<640;n++,s+=8,d++){u32 a=s[0],b=s[1],c=s[2],e=s[3],f=s[4],g=s[5],h=s[6],i=s[7];
 SW(a,f,16,0xFFFF)SW(b,g,16,0xFFFF)SW(c,h,16,0xFFFF)SW(e,i,16,0xFFFF)SW(a,c,8,0xFF00FF)SW(b,e,8,0xFF00FF)SW(f,h,8,0xFF00FF)SW(g,i,8,0xFF00FF)
 SW(a,b,4,0xF0F0F0F)SW(c,e,4,0xF0F0F0F)SW(f,g,4,0xF0F0F0F)SW(h,i,4,0xF0F0F0F)SW(a,f,2,0x33333333)SW(b,g,2,0x33333333)SW(c,h,2,0x33333333)SW(e,i,2,0x33333333)
 SW(a,c,1,0x55555555)SW(b,e,1,0x55555555)SW(f,h,1,0x55555555)SW(g,i,1,0x55555555)
 d[0]=a;d[2560]=b;d[5120]=c;d[7680]=e;d[10240]=f;d[12800]=g;d[15360]=h;d[17920]=i;}
 u32 x=0;for(n=0;n<640;n+=7)x=x*5+((u32*)(BUF+0x20000))[n]+((u32*)(BUF+0x20000))[n+12800];return x;}
// Doom's column and span drawers: texture, light table, screen.
static NI void column(u8*d,const u8*t,const u8*l,u32 f,u32 st,int n){do{*d=l[t[(f>>16)&127]];d+=320;f+=st;}while(--n);}
static NI void span(u8*d,const u8*t,const u8*l,u32 x,u32 y,u32 dx,u32 dy,int n){do{*d++=l[t[((y>>10)&0xFC0)|((x>>16)&63)]];x+=dx;y+=dy;}while(--n);}
static NI u32 draw(void){u8*t=BUF,*l=BUF+0x8000,*s=BUF+0x60000;int i;for(i=0;i<256;i++)l[i]=i*7;MARK=0x106;
 for(i=0;i<160;i++)column(s+i,t+(i&31)*128,l,i<<14,0xC000+i*50,100);for(i=0;i<64;i++)span(s+32000+i*320,t+0x4000,l,i<<15,i<<14,0xB000+i*99,0x5000,320);MARK=0x206;
 u32 x=0;for(i=0;i<52000;i+=97)x=x*3+s[i];return x;}
// Fixed-point 3D: rotate, project.
static NI u32 geom(void){s32 m[9]={60000,-12000,9000,14000,58000,-20000,-7000,21000,61000};s16*p=(s16*)BUF;u32 x=0;int i;
 for(i=0;i<600;i++,p+=3){s32 a=p[0]>>3,b=p[1]>>3,c=p[2]>>3;s32 X=(m[0]>>4)*a+(m[1]>>4)*b+(m[2]>>4)*c,Y=(m[3]>>4)*a+(m[4]>>4)*b+(m[5]>>4)*c,Z=((m[6]>>4)*a+(m[7]>>4)*b+(m[8]>>4)*c>>12)+9000;x+=X/Z+(Y/Z<<8);}return x;}
// Pointers: a list through 128 KB in random order.
static NI u32 chase(void){u32**a=(u32**)BUF;int i;for(i=0;i<8192;i++)a[i*4]=(u32*)&a[((i*2053+1237)&8191)*4];MARK=0x108;u32*p=(u32*)a;for(i=0;i<8192;i++)p=(u32*)*p;MARK=0x208;return(u32)p;}
// Byte-oriented unpacking (LZ), branchy.
static NI u32 unpack(void){u8*s=BUF,*d=BUF+0x30000,*e,*q=s;int i;for(i=0;i<3000;i++){u32 r=rnd();if((r&3)&&i>40){*q++=0x80|(r>>8&15);*q++=1+(r>>16&127);}else{int n=1+(r>>8&7);*q++=n;while(n--)*q++=r>>=3;}}*q=0;MARK=0x109;
 e=d;for(;;){u8 c=*s++;if(!c)break;if(c&0x80){int n=(c&15)+3;u8*f=e-*s++;do*e++=*f++;while(--n);}else do*e++=*s++;while(--c);}MARK=0x209;u32 x=0;for(i=0;i<2000;i++)x=x*3+d[i];return x+(e-d);}
int main(void){u32 r;
#define RUN(n,f) seed=0x12345678+n;MARK=0x100+n;r=f();MARK=0x200+n;SUM=r;
 int k;for(k=0;k<2500;k++)((int*)A2)[k]=0;for(k=0;k<50;k++)A1[k]=0;
 RUN(1,dhry)RUN(2,qs)RUN(3,crc)RUN(4,copy)RUN(5,c2p)RUN(6,draw)RUN(7,geom)RUN(8,chase)RUN(9,unpack)return 0;}
