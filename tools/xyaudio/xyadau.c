/* xyadau: call the stock Autochips libadau.so (ADAU1701 DSP / 3313 volume) from a
 * bionic-dynamic binary built without the NDK. Usage:
 *   xyadau <libpath> open | adc N | amp N | maxvol N | vol A B | v3313 CH VOL | gain3313 A B | close
 * Several commands can be chained: xyadau lib open adc 8 amp 100 vol 30 30 */
typedef int (*f0)(void); typedef int (*f1)(int); typedef int (*f2)(int,int);
void *dlopen(const char*,int); void *dlsym(void*,const char*); char *dlerror(void);
static long sys3(long n,long a,long b,long c){register long r0 asm("r0")=a,r1 asm("r1")=b,r2 asm("r2")=c,r7 asm("r7")=n;asm volatile("svc 0":"+r"(r0):"r"(r1),"r"(r2),"r"(r7):"memory");return r0;}
static int slen(const char*s){int n=0;while(s&&s[n])n++;return n;}
static void out(const char*s){sys3(4,1,(long)s,slen(s));}
static void outn(long v){char b[16];int i=15;b[i]=0;int neg=v<0;if(neg)v=-v;do{b[--i]='0'+v%10;v/=10;}while(v);if(neg)b[--i]='-';out(b+i);}
static int eq(const char*a,const char*b){while(*a&&*a==*b){a++;b++;}return *a==*b;}
static long num(const char*s){long v=0;int n=0;if(*s=='-'){n=1;s++;}while(*s>='0'&&*s<='9')v=v*10+(*s++-'0');return n?-v:v;}
int c_start(long *sp){
  int argc=(int)sp[0]; char **argv=(char**)(sp+1);
  if(argc<3){out("usage: xyadau <libadau.so> cmd...\n");return 2;}
  void *h=dlopen(argv[1],2); if(!h){out("dlopen failed: ");out(dlerror());out("\n");return 1;}
  for(int i=2;i<argc;i++){
    const char*c=argv[i]; long r=-999;
    if(eq(c,"open")) r=((f0)dlsym(h,"adau_open_device"))();
    else if(eq(c,"close")) r=((f0)dlsym(h,"adau_close_device"))();
    else if(eq(c,"adc")&&i+1<argc) r=((f1)dlsym(h,"setAdcIn"))(num(argv[++i]));
    else if(eq(c,"amp")&&i+1<argc) r=((f1)dlsym(h,"adau_amp"))(num(argv[++i]));
    else if(eq(c,"maxvol")&&i+1<argc) r=((f1)dlsym(h,"adau_maxvol"))(num(argv[++i]));
    else if(eq(c,"vol")&&i+2<argc){int a=num(argv[++i]);r=((f2)dlsym(h,"adau_vol"))(a,num(argv[++i]));}
    else if(eq(c,"v3313")&&i+2<argc){int a=num(argv[++i]);r=((f2)dlsym(h,"set3313vol"))(a,num(argv[++i]));}
    else {out("bad cmd: ");out(c);out("\n");return 2;}
    out(c);out(" -> ");outn(r);out("\n");
  }
  return 0;
}
