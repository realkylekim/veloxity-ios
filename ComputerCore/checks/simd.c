// Freestanding i386 differential test for asbestos. The decoder currently has
// some MMX and SSE/SSE2, no SSE3 or SSSE3 vector operations.
typedef unsigned char U8;
typedef unsigned short U16;
typedef unsigned U32;
typedef unsigned long long U64;
typedef signed char I8;
typedef short I16;
typedef int I32;
typedef union {
    U8 b[16]; U16 w[8]; U32 d[4]; U64 q[2];
    I8 sb[16]; I16 sw[8]; I32 sd[4]; float f[4]; double g[2];
} V __attribute__((aligned(16)));

void *memcpy(void *d, const void *s, unsigned n) {
    for (unsigned i=0; i<n; i++) ((U8 *)d)[i]=((const U8 *)s)[i];
    return d;
}
void *memset(void *d, int c, unsigned n) {
    for (unsigned i=0; i<n; i++) ((U8 *)d)[i]=c;
    return d;
}
static void print(const char *s) {
    unsigned n=0;
    while (s[n]) n++;
    unsigned result; asm volatile("int $0x80":"=a"(result):"a"(4),"b"(1),"c"(s),"d"(n):"memory");
}
static void number(unsigned x) {
    char buf[12]={0}, *p=buf+11;
    do { *--p='0'+x%10; x/=10; } while (x);
    print(p);
}
static const char *current;
static unsigned checks, failed, seed=42;
static U32 random32(void) {
    seed^=seed<<13; seed^=seed>>17; seed^=seed<<5;
    return seed;
}
static void check(const char *name, int k, V got, V want, int bytes) {
    checks++;
    for (int i=0;i<bytes;i++) if (got.b[i]!=want.b[i]) {
        failed++;
        if (failed<=32) {
            print(name); print(" "); print(current); print(" case "); number(k); print(" byte "); number(i);
            print(" expected "); number(want.b[i]); print(" got "); number(got.b[i]); print("\n");
        }
        return;
    }
}
static int clamp(int v,int lo,int hi) { return v<lo?lo:v>hi?hi:v; }
static U8 arena[8192] __attribute__((aligned(4096)))={1};
// Include unaligned operands (accepted by iSH even for legacy packed math)
// and splits across guest pages. Keep aligned-only transfers aligned.
static U8 *operand(int form, V val) {
    U8 *p=arena+(form==3?3:form==4?4095:0);
    memcpy(p,&val,16);
    return p;
}
static const char *forms[]={"rr","same","mem","unaligned","split"};
#define STR_(x) #x
#define STR(x) STR_(x)
#define ASM2(load,reg,op,src) asm volatile( \
    load " %[a],%%" reg "1; " load " %[b],%%" reg "2; " \
    op " " src ",%%" reg "1; " load " %%" reg "1,%[out]" \
    : [out]"=m"(out) : [a]"m"(a),[b]"m"(b),[p]"r"(p) : "memory")
#define RUN(load,reg,op) do { \
    if (form==0) ASM2(load,reg,op,"%%" reg "2"); \
    else if (form==1) ASM2(load,reg,op,"%%" reg "1"); \
    else ASM2(load,reg,op,"(%[p])"); \
} while(0)
#define X(op) RUN("movdqu","xmm",op)
#define M(op) RUN("movq","mm",op)
#define VERIFY(op,n) check(op,k,out,r,n)
#define LANES(field,expr) do { for (int i=0;i<16/(int)sizeof(r.field[0]);i++) r.field[i]=(expr); } while(0)
#define SIMD(op,field,expr) do { LANES(field,expr); X(#op); VERIFY(#op,16); } while(0)
#define BOTH(op,field,expr) do { SIMD(op,field,expr); M(#op); VERIFY("mm." #op,8); } while(0)
#define BASIC(t,st) \
    BOTH(padd##t,t,a.t[i]+b.t[i]); BOTH(psub##t,t,a.t[i]-b.t[i]); \
    BOTH(pcmpeq##t,t,-(a.t[i]==b.t[i])); BOTH(pcmpgt##t,t,-(a.st[i]>b.st[i]))
#define SAT(t,st,limit) \
    SIMD(paddus##t,t,clamp(a.t[i]+b.t[i],0,2*limit+1)); \
    SIMD(psubus##t,t,clamp(a.t[i]-b.t[i],0,2*limit+1)); \
    SIMD(padds##t,t,clamp(a.st[i]+b.st[i],-limit-1,limit)); \
    SIMD(psubs##t,t,clamp(a.st[i]-b.st[i],-limit-1,limit)); \
    SIMD(pavg##t,t,(a.t[i]+b.t[i]+1)/2)
#define LOGIC(suffix) \
    SIMD(and##suffix,q,a.q[i]&b.q[i]); SIMD(andn##suffix,q,~a.q[i]&b.q[i]); \
    SIMD(or##suffix,q,a.q[i]|b.q[i]); SIMD(xor##suffix,q,a.q[i]^b.q[i])
#define UNPACK(suffix,t,half) \
    SIMD(punpckl##suffix,t,(i&1?b:a).t[i/2]); SIMD(punpckh##suffix,t,(i&1?b:a).t[i/2+half])
static void integer(V a,V b,int form,int k) {
    V out={0},r;
    U8 *p=operand(form,b);
    SIMD(cvtdq2ps,f,b.sd[i]); SIMD(cvtdq2pd,g,b.sd[i]);
    BASIC(b,sb); BASIC(w,sw); BASIC(d,sd);
    BOTH(paddq,q,a.q[i]+b.q[i]); BOTH(psubq,q,a.q[i]-b.q[i]);
    SAT(b,sb,127); SAT(w,sw,32767);
    BOTH(pand,q,a.q[i]&b.q[i]); BOTH(por,q,a.q[i]|b.q[i]); BOTH(pxor,q,a.q[i]^b.q[i]);
    SIMD(pandn,q,~a.q[i]&b.q[i]);
    LOGIC(ps); LOGIC(pd);
    SIMD(pminub,b,a.b[i]<b.b[i]?a.b[i]:b.b[i]);
    SIMD(pmaxub,b,a.b[i]>b.b[i]?a.b[i]:b.b[i]);
    SIMD(pminsw,w,a.sw[i]<b.sw[i]?a.sw[i]:b.sw[i]);
    SIMD(pmaxsw,w,a.sw[i]>b.sw[i]?a.sw[i]:b.sw[i]);
    BOTH(pmullw,w,(U32)a.w[i]*b.w[i]);
    BOTH(pmulhw,w,(a.sw[i]*b.sw[i])>>16);
    SIMD(pmulhuw,w,((U32)a.w[i]*b.w[i])>>16);
    BOTH(pmuludq,q,(U64)a.d[i*2]*b.d[i*2]);
    SIMD(pmaddwd,d,(U32)(a.sw[2*i]*b.sw[2*i])+a.sw[2*i+1]*b.sw[2*i+1]);
    r=(V){0};
    for(int i=0;i<16;i++) r.q[i/8]+=__builtin_abs(a.b[i]-b.b[i]);
    X("psadbw"); VERIFY("psadbw",16);
    UNPACK(bw,b,8); UNPACK(wd,w,4); UNPACK(dq,d,2); UNPACK(qdq,q,1);
    SIMD(unpcklps,d,(i&1?b:a).d[i/2]); M("punpckldq"); VERIFY("mm.punpckldq",8);
    SIMD(unpckhps,d,(i&1?b:a).d[i/2+2]);
    SIMD(unpcklpd,q,(i?b:a).q[0]); SIMD(unpckhpd,q,(i?b:a).q[1]);
    SIMD(packsswb,b,clamp((i<8?a:b).sw[i%8],-128,127));
    SIMD(packuswb,b,clamp((i<8?a:b).sw[i%8],0,255));
    SIMD(packssdw,w,clamp((i<4?a:b).sd[i%4],-32768,32767));
    U64 count=b.q[0];
#define SHIFT(t,n) \
    BOTH(psll##t,t,count>=n?0:(U64)a.t[i]<<count); \
    BOTH(psrl##t,t,count>=n?0:a.t[i]>>count)
    SHIFT(w,16); SHIFT(d,32); SHIFT(q,64);
    BOTH(psraw,w,a.sw[i]>>(count>=16?15:count));
    BOTH(psrad,d,a.sd[i]>>(count>=32?31:count));
#define SHUFFLE(j) do { \
    LANES(d,b.d[j>>(2*i)&3]); X("pshufd $" #j ","); VERIFY("pshufd",16); \
    LANES(w,i<4?b.w[j>>(2*i)&3]:b.w[i]); X("pshuflw $" #j ","); VERIFY("pshuflw",16); \
    M("pshufw $" #j ","); VERIFY("mm.pshufw",8); \
    LANES(w,i<4?b.w[i]:b.w[4+(j>>(2*(i-4))&3)]); X("pshufhw $" #j ","); VERIFY("pshufhw",16); \
    LANES(d,(i<2?a:b).d[j>>(2*i)&3]); X("shufps $" #j ","); VERIFY("shufps",16); \
    LANES(q,(i?b:a).q[j>>i&1]); X("shufpd $" #j ","); VERIFY("shufpd",16); \
} while(0)
    SHUFFLE(0); SHUFFLE(0x1b); SHUFFLE(0xb1); SHUFFLE(0xff);
    if (form==0) {
#define IMM(op,t,j,expr) do { LANES(t,expr); \
    asm volatile("movdqu %1,%%xmm1; " #op " $" STR(j) ",%%xmm1; movdqu %%xmm1,%0":"=m"(out):"m"(a)); \
    VERIFY(#op ".imm",16); \
    asm volatile("movq %1,%%mm1; " #op " $" STR(j) ",%%mm1; movq %%mm1,%0":"=m"(out):"m"(a)); \
    VERIFY("mm." #op ".imm",8); } while(0)
#define IMMS(j) do { int c=j; \
    IMM(psllw,w,j,c>=16?0:(U32)a.w[i]<<c); IMM(psrlw,w,j,c>=16?0:a.w[i]>>c); \
    IMM(pslld,d,j,c>=32?0:a.d[i]<<c); IMM(psrld,d,j,c>=32?0:a.d[i]>>c); \
    IMM(psllq,q,j,c>=64?0:a.q[i]<<c); IMM(psrlq,q,j,c>=64?0:a.q[i]>>c); \
    IMM(psraw,w,j,a.sw[i]>>(c>=16?15:c)); IMM(psrad,d,j,a.sd[i]>>(c>=32?31:c)); \
    LANES(b,i<c?0:a.b[i-c]); \
    asm volatile("movdqu %1,%%xmm1; pslldq $" #j ",%%xmm1; movdqu %%xmm1,%0":"=m"(out):"m"(a)); \
    VERIFY("pslldq",16); LANES(b,i+c>=16?0:a.b[i+c]); \
    asm volatile("movdqu %1,%%xmm1; psrldq $" #j ",%%xmm1; movdqu %%xmm1,%0":"=m"(out):"m"(a)); \
    VERIFY("psrldq",16); } while(0)
        IMMS(0); IMMS(7); IMMS(16); IMMS(32); IMMS(64); IMMS(255);
    }
    asm volatile("emms");
}
static void moves(V a,V b,int form,int k) {
    U8 *p=operand(form,b);
    V out={0},r=b;
    X("movups"); VERIFY("movups",16);
    X("movupd"); VERIFY("movupd",16);
    X("movdqu"); VERIFY("movdqu",16);
    M("movq"); VERIFY("mm.movq",8);
    if (form<=2) {
        X("movaps"); VERIFY("movaps",16);
        X("movapd"); VERIFY("movapd",16);
        X("movdqa"); VERIFY("movdqa",16);
    }
    r.q[1]=0; X("movq"); VERIFY("movq",16);
    r=form<2?a:(V){0}; r.q[0]=b.q[0]; X("movsd"); VERIFY("movsd",16);
    r=form<2?a:(V){0}; r.d[0]=b.d[0]; X("movss"); VERIFY("movss",16);
    if (form<2) {
        r=a; r.q[1]=b.q[0]; if(form) ASM2("movdqu","xmm","movlhps","%%xmm1"); else ASM2("movdqu","xmm","movlhps","%%xmm2"); VERIFY("movlhps",16);
        r=a; r.q[0]=b.q[1]; if(form) ASM2("movdqu","xmm","movhlps","%%xmm1"); else ASM2("movdqu","xmm","movhlps","%%xmm2"); VERIFY("movhlps",16);
    } else {
        r=a; r.q[0]=b.q[0]; ASM2("movdqu","xmm","movlps","(%[p])"); VERIFY("movlps",16); ASM2("movdqu","xmm","movlpd","(%[p])"); VERIFY("movlpd",16);
        r=a; r.q[1]=b.q[0]; ASM2("movdqu","xmm","movhps","(%[p])"); VERIFY("movhps",16); ASM2("movdqu","xmm","movhpd","(%[p])"); VERIFY("movhpd",16);
#define STORE(load,reg,op,n,start) do { \
    memcpy(p,&b,16); r=b; memcpy(&r,a.b+start,n); \
    asm volatile(load " %0,%%" reg "1; " #op " %%" reg "1,(%1); sfence"::"m"(a),"r"(p):"memory"); \
    memcpy(&out,p,16); VERIFY(reg "." #op ".store",16); } while(0)
#define ST(op,n,off) STORE("movdqu","xmm",op,n,off)
        ST(movd,4,0); ST(movss,4,0); ST(movsd,8,0); ST(movq,8,0);
        ST(movlps,8,0); ST(movlpd,8,0); ST(movhps,8,8); ST(movhpd,8,8);
        ST(movups,16,0); ST(movupd,16,0); ST(movdqu,16,0);
        STORE("movq","mm",movq,8,0); STORE("movq","mm",movd,4,0);
        if(form==2) {
            ST(movntdq,16,0); ST(movntps,16,0); ST(movntpd,16,0);
            ST(movdqa,16,0); ST(movaps,16,0); ST(movapd,16,0);
            STORE("movq","mm",movntq,8,0);
        }
        memcpy(p,&b,16);
    }
#define FROM_INT(load,reg,op,n) do { \
    if (form<2) asm volatile(load " %1,%%" reg "1; " op " %2,%%" reg "1; " load " %%" reg "1,%0":"=m"(out):"m"(a),"r"(b.d[0])); \
    else asm volatile(load " %1,%%" reg "1; " op " (%2),%%" reg "1; " load " %%" reg "1,%0":"=m"(out):"m"(a),"r"(p):"memory"); \
    VERIFY(reg "." op,n); } while(0)
    r=(V){.d={b.d[0]}};
    FROM_INT("movdqu","xmm","movd",16); FROM_INT("movq","mm","movd",8);
    r=a; r.f[0]=b.sd[0]; FROM_INT("movdqu","xmm","cvtsi2ss",16);
    r=a; r.g[0]=b.sd[0]; FROM_INT("movdqu","xmm","cvtsi2sd",16);
#define TO_INT(load,reg,op,expected) do { \
    r.d[0]=(expected); asm volatile(load " %1,%%" reg "1; " op " %%" reg "1,%0":"=r"(out.d[0]):"m"(a)); \
    VERIFY(reg "." op,4); } while(0)
#define WORD(j) do { r=a; r.w[j]=b.w[0]; FROM_INT("movdqu","xmm","pinsrw $" #j ",",16); \
    r=a; r.w[j%4]=b.w[0]; FROM_INT("movq","mm","pinsrw $" #j ",",8); \
    TO_INT("movdqu","xmm","pextrw $" #j ",",a.w[j]); } while(0)
    WORD(0); WORD(1); WORD(2); WORD(3); WORD(4); WORD(5); WORD(6); WORD(7);
    if (!form) {
        unsigned mask=0;
        for (int i=0;i<16;i++) mask|=(a.b[i]>>7)<<i;
        TO_INT("movdqu","xmm","pmovmskb",mask);
        TO_INT("movq","mm","pmovmskb",mask&255);
        TO_INT("movdqu","xmm","movd",a.d[0]);
        TO_INT("movq","mm","movd",a.d[0]);
        TO_INT("movdqu","xmm","movmskps",(mask>>3&1)|(mask>>6&2)|(mask>>9&4)|(mask>>12&8));
        TO_INT("movdqu","xmm","movmskpd",(mask>>7&1)|(mask>>14&2));
    }
    asm volatile("emms");
}

static double root(double v) {
    double y;
    asm("fldl %1; fsqrt; fstpl %0":"=m"(y):"m"(v));
    return y;
}
static int convert(double v,int nearest) {
    if (!(v>=-2147483648.0 && v<2147483648.0)) return (-2147483647-1);
    int n=(int)v;
    double delta=__builtin_fabs(v-n);
    if(nearest && (delta>0.5 || (delta==0.5 && (n&1)))) return (U32)n+(v<0?-1:1);
    return n;
}
static void floating(V a,V b,int form,int k,int single) {
    U8 *p=operand(form,b);
    V out,r;
#define FP(op,t,n,expr) do { r=a; for(int i=0;i<n;i++) {double x=a.t[i],y=b.t[i]; (void)x; r.t[i]=(expr);} \
    X(op); \
    /* Invalid arithmetic can produce different quiet NaN signs on Arm and x87. */ \
    for(int i=0;i<n;i++) if(__builtin_isnan(r.t[i]) && __builtin_isnan(out.t[i])) out.t[i]=r.t[i]; \
    VERIFY(op,16); } while(0)
#define PRED(j,suf,t,bits,n) do { r=a; for(int i=0;i<n;i++){double x=a.t[i],y=b.t[i]; \
    int test=(j%4==0?x==y:j%4==1?x<y:j%4==2?x<=y:x!=x||y!=y); r.bits[i]=-(test^(j>=4));} \
    X("cmp" #suf " $" #j ","); VERIFY("cmp" #suf #j,16); } while(0)
#define ARITH(suf,t,bits,n) do { \
    FP("add" #suf,t,n,x+y); FP("sub" #suf,t,n,x-y); FP("mul" #suf,t,n,x*y); \
    FP("div" #suf,t,n,x/y); FP("sqrt" #suf,t,n,root(y)); \
    FP("min" #suf,t,n,x<y?x:y); FP("max" #suf,t,n,x>y?x:y); \
    PRED(0,suf,t,bits,n); PRED(1,suf,t,bits,n); PRED(2,suf,t,bits,n); PRED(3,suf,t,bits,n); \
    PRED(4,suf,t,bits,n); PRED(5,suf,t,bits,n); PRED(6,suf,t,bits,n); PRED(7,suf,t,bits,n); } while(0)
#define CVTI(op,val,round) do { r.sd[0]=convert(val,round); \
    if(form<2) asm volatile("movdqu %1,%%xmm1; " #op " %%xmm1,%0":"=r"(out.d[0]):"m"(b)); \
    else asm volatile(#op " (%1),%0":"=r"(out.d[0]):"r"(p):"memory"); VERIFY(#op,4); } while(0)
#define FLAGS(op,src) asm volatile("movdqu %1,%%xmm1; movdqu %2,%%xmm2; " #op " " src ",%%xmm1; pushfl; popl %0" \
    :"=r"(out.d[0]):"m"(a),"m"(b),"r"(p):"cc","memory")
#define COMI(op,t) do { r.d[0]=(__builtin_isnan(a.t[0])||__builtin_isnan(b.t[0]))?69:a.t[0]<b.t[0]?1:a.t[0]==b.t[0]?64:0; \
    if(!form) FLAGS(op,"%%xmm2"); else if(form==1) FLAGS(op,"%%xmm1"); else FLAGS(op,"(%3)"); \
    out.d[0]&=0x8d5; VERIFY(#op,4); } while(0)
    if(single) {
        ARITH(ps,f,d,4); ARITH(ss,f,d,1);
        FP("rcpps",f,4,1/y); FP("rcpss",f,1,1/y);
        FP("rsqrtps",f,4,1/(float)root(y)); FP("rsqrtss",f,1,1/(float)root(y));
        SIMD(cvtps2pd,g,b.f[i]); SIMD(cvtps2dq,d,convert(b.f[i],1));
        SIMD(cvttps2dq,d,convert(b.f[i],0));
        r=a; r.g[0]=b.f[0]; X("cvtss2sd"); VERIFY("cvtss2sd",16);
        CVTI(cvtss2si,b.f[0],1); CVTI(cvttss2si,b.f[0],0);
        COMI(comiss,f); COMI(ucomiss,f);
    } else {
        ARITH(pd,g,q,2); ARITH(sd,g,q,1);
        SIMD(cvtpd2ps,f,i<2?b.g[i]:0); SIMD(cvtpd2dq,d,i<2?convert(b.g[i],1):0);
        SIMD(cvttpd2dq,d,i<2?convert(b.g[i],0):0);
        r=a; r.f[0]=b.g[0]; X("cvtsd2ss"); VERIFY("cvtsd2ss",16);
        CVTI(cvtsd2si,b.g[0],1); CVTI(cvttsd2si,b.g[0],0);
        COMI(comisd,g); COMI(ucomisd,g);
    }
}
// Four-pixel inner loops from the i386 pixman 0.46.4 paths. Keep the SIMD
// instruction order, spills and branches. C supplies the address arithmetic.
#define WORDS(x) {.w={x,x,x,x,x,x,x,x}}
static const V bias=WORDS(128), scale=WORDS(257), invert=WORDS(255);
#define CONSTANTS [bias]"m"(bias), [scale]"m"(scale), [inv]"m"(invert)
static void over(const U8 *src,V *dst,int combine) {
    V hi,ones;
    // combine_over_u and composite_over_8888_8888 differ in the alpha test.
#define OVER(test) asm volatile( \
        "pcmpeqd %%xmm7,%%xmm7; xorps %%xmm4,%%xmm4; movaps %%xmm7,%[ones];" \
        "movups (%[s]),%%xmm1; movaps %%xmm1,%%xmm0; pcmpeqb %%xmm4,%%xmm0;" \
        "pmovmskb %%xmm0,%%eax; cmpl $65535,%%eax; je 2f;" \
        "movaps %[ones],%%xmm0; pcmpeqb %%xmm1,%%xmm0; pmovmskb %%xmm0,%%eax;" \
        "notl %%eax; " test " $0x8888,%%eax; jne 1f; movaps %%xmm1,%[d]; jmp 2f;" \
        "1: movaps %[d],%%xmm0; movaps %%xmm1,%%xmm3; movaps %[inv],%%xmm2;" \
        "punpckhbw %%xmm4,%%xmm1; punpcklbw %%xmm4,%%xmm3; pshuflw $255,%%xmm1,%%xmm5;" \
        "movaps %[bias],%%xmm6; movaps %%xmm0,%%xmm7; punpckhbw %%xmm4,%%xmm0;" \
        "pshufhw $255,%%xmm5,%%xmm5; movaps %%xmm0,%[hi]; pshuflw $255,%%xmm3,%%xmm0;" \
        "punpcklbw %%xmm4,%%xmm7; pshufhw $255,%%xmm0,%%xmm0;" \
        "xorps %%xmm2,%%xmm0; xorps %%xmm5,%%xmm2; movaps %[scale],%%xmm5;" \
        "pmullw %[hi],%%xmm2; pmullw %%xmm7,%%xmm0; paddusw %%xmm6,%%xmm2;" \
        "pmulhuw %%xmm5,%%xmm2; paddusw %%xmm6,%%xmm0; pmulhuw %%xmm5,%%xmm0;" \
        "paddusb %%xmm2,%%xmm1; paddusb %%xmm0,%%xmm3; packuswb %%xmm1,%%xmm3;" \
        "movaps %%xmm3,%[d]; 2:" \
        : [d]"+m"(*dst),[hi]"=&m"(hi),[ones]"=&m"(ones) \
        : [s]"r"(src),CONSTANTS : "eax","cc","memory")
    if (combine) OVER("testl"); else OVER("andl");
}

// The pad-repeat bilinear run at the edge of a scaled image uses two copies
// of each boundary pixel. Unlike the scalar tail, the block uses all 16 bytes.
static V bilinear(U32 top,U32 bottom,int y,int x) {
    V a={.d={top,top}}, b={.d={bottom,bottom}}, out;
    V horizontal={.w={128-x,x,128-x,x,128-x,x,128-x,x}};
    int iy=128-y;
    asm volatile(
        "xorps %%xmm6,%%xmm6; movd %[iy],%%xmm2; movd %[y],%%xmm0;"
        "punpcklwd %%xmm2,%%xmm2; punpcklwd %%xmm0,%%xmm0;"
        "pshufd $0,%%xmm2,%%xmm2; pshufd $0,%%xmm0,%%xmm0;"
        "movq %[a],%%xmm3; movq %[b],%%xmm4; xorps %%xmm6,%%xmm6;"
        "movaps %%xmm3,%%xmm5; movaps %%xmm4,%%xmm1;"
        "punpcklbw %%xmm6,%%xmm5; punpcklbw %%xmm6,%%xmm1;"
        "pmullw %%xmm0,%%xmm1; pmullw %%xmm2,%%xmm5; paddw %%xmm1,%%xmm5;"
        "punpcklqdq %%xmm5,%%xmm1; punpckhwd %%xmm5,%%xmm1;"
        "pmaddwd %[x],%%xmm1; movaps %%xmm1,%%xmm5; psrld $14,%%xmm5;"
        "packssdw %%xmm5,%%xmm5; packuswb %%xmm5,%%xmm5; movaps %%xmm5,%[out]"
        : [out]"=m"(out) : [a]"m"(a), [b]"m"(b), [iy]"m"(iy), [y]"m"(y), [x]"m"(horizontal));
    return out;
}
static void masked_over(V src,V *dst,int alpha) {
    V mask=WORDS(alpha),hi,lo,tmp;
    asm volatile(
        "xorps %%xmm4,%%xmm4; movaps %[mask],%%xmm0;"
        "movups %[s],%%xmm2; movaps %%xmm2,%%xmm1; pcmpeqb %%xmm4,%%xmm1;"
        "pmovmskb %%xmm1,%%eax; cmpl $65535,%%eax; je 1f;"
        "movaps %[d],%%xmm1; movaps %%xmm2,%%xmm3; punpckhbw %%xmm4,%%xmm2;"
        "movaps %[scale],%%xmm6; punpcklbw %%xmm4,%%xmm3; pshuflw $255,%%xmm2,%%xmm5;"
        "movaps %%xmm1,%%xmm7; punpckhbw %%xmm4,%%xmm1; pshufhw $255,%%xmm5,%%xmm5;"
        "movaps %%xmm1,%[hi]; pmullw %%xmm0,%%xmm5; pmullw %%xmm0,%%xmm2;"
        "punpcklbw %%xmm4,%%xmm7; pshuflw $255,%%xmm3,%%xmm1; pmullw %%xmm0,%%xmm3;"
        "movaps %%xmm7,%[lo]; movaps %[bias],%%xmm7; pshufhw $255,%%xmm1,%%xmm1;"
        "pmullw %%xmm0,%%xmm1; paddusw %%xmm7,%%xmm5; paddusw %%xmm7,%%xmm2;"
        "pmulhuw %%xmm6,%%xmm5; pmulhuw %%xmm6,%%xmm2; paddusw %%xmm7,%%xmm3;"
        "pmulhuw %%xmm6,%%xmm3; paddusw %%xmm7,%%xmm1; pmulhuw %%xmm6,%%xmm1;"
        "movaps %%xmm3,%[tmp]; movaps %[inv],%%xmm3; xorps %%xmm3,%%xmm1; xorps %%xmm5,%%xmm3;"
        "pmullw %[hi],%%xmm3; paddusw %%xmm7,%%xmm3; pmulhuw %%xmm6,%%xmm3;"
        "pmullw %[lo],%%xmm1; paddusw %%xmm7,%%xmm1; pmulhuw %%xmm6,%%xmm1;"
        "paddusb %[tmp],%%xmm1; paddusb %%xmm3,%%xmm2; packuswb %%xmm2,%%xmm1; movaps %%xmm1,%[d]; 1:"
        : [d]"+m"(*dst),[hi]"=&m"(hi),[lo]"=&m"(lo),[tmp]"=&m"(tmp)
        : [s]"m"(src),[mask]"m"(mask),CONSTANTS : "eax","cc");
}
static unsigned mul255(unsigned a,unsigned b) { return (a*b+127)/255; }
static V reference_over(V s,V d,unsigned m) {
    for(int i=0;i<16;i++) {
        unsigned a=mul255(s.b[i|3],m);
        d.b[i]=clamp(mul255(s.b[i],m)+mul255(d.b[i],255-a),0,255);
    }
    return d;
}
static void pixels(V a,V b,int k) {
    V r,out,solid;
    current="pixels";
    if (!k) {
        a=(V){.d={0xefefefef,0xefefefef,0xefefefef,0xefefefef}};
        b=(V){.d={0xff101010,0xff101010,0xff101010,0xff101010}};
    }
    int y=random32()%128;
    out=bilinear(a.d[0],a.d[1],y,random32()%128);
    LANES(b,(a.b[i%4]*(128-y)+a.b[4+i%4]*y)/128);
    VERIFY("bilinear.pad",16);
    V ground=b;
    over(out.b,&ground,0);
    check("bilinear.over",k,ground,reference_over(r,b,255),16);
    for(int j=0;j<2;j++) {
        out=b; over(operand(3+j,a),&out,j);
        check(j?"combine_over_u":"composite_over_8888_8888",k,out,reference_over(a,b,255),16);
    }
    unsigned m=k==0?239:b.b[0];
    out=b; masked_over(a,&out,m);
    check("over_8888_n_8888",k,out,reference_over(a,b,m),16);
    asm volatile("movups %1,%%xmm0; paddusb %2,%%xmm0; movaps %%xmm0,%0"
        :"=m"(out):"m"(a),"m"(b));
    LANES(b,clamp(a.b[i]+b.b[i],0,255)); VERIFY("add",16);
    // IN with a solid multiplier, including the transparent fast path.
    V factor=WORDS(m);
    out=(V){0};
    asm volatile(
        "xorps %%xmm2,%%xmm2; xorps %%xmm3,%%xmm3; movaps %[m],%%xmm1;"
        "movups %[a],%%xmm0; movaps %%xmm0,%%xmm4; pcmpeqd %%xmm3,%%xmm4;"
        "pmovmskb %%xmm4,%%eax; cmpl $65535,%%eax; je 1f;"
        "movaps %%xmm0,%%xmm4; punpckhbw %%xmm2,%%xmm0; movaps %[bias],%%xmm5;"
        "punpcklbw %%xmm2,%%xmm4; pmullw %%xmm1,%%xmm0; pmullw %%xmm1,%%xmm4;"
        "paddusw %%xmm5,%%xmm0; paddusw %%xmm5,%%xmm4; movaps %[scale],%%xmm5;"
        "pmulhuw %%xmm5,%%xmm4; pmulhuw %%xmm5,%%xmm0; packuswb %%xmm0,%%xmm4;"
        "movaps %%xmm4,%[out]; 1:"
        :[out]"+m"(out):[a]"m"(a),[m]"m"(factor),CONSTANTS:"eax","cc");
    LANES(b,mul255(a.b[i],m)); VERIFY("in",16);
    for(int i=0;i<8;i++) solid.w[i]=a.b[i%4];
    out=b;
    asm volatile(
        "xorps %%xmm2,%%xmm2; movaps %[solid],%%xmm1; movl %[m],%%eax; testl %%eax,%%eax; je 1f;"
        "movd %%eax,%%xmm0; movaps %[bias],%%xmm6; movaps %[out],%%xmm3;"
        "punpcklbw %%xmm2,%%xmm0; punpcklbw %%xmm2,%%xmm0; movaps %%xmm3,%%xmm4;"
        "punpckhbw %%xmm2,%%xmm3; movaps %%xmm0,%%xmm5; punpckhbw %%xmm2,%%xmm0;"
        "punpcklbw %%xmm2,%%xmm4; punpcklbw %%xmm2,%%xmm5; pshuflw $0,%%xmm0,%%xmm0;"
        "pshuflw $0,%%xmm5,%%xmm5; pshufhw $0,%%xmm0,%%xmm0; pshufhw $0,%%xmm5,%%xmm5;"
        "pmullw %%xmm1,%%xmm0; pmullw %%xmm1,%%xmm5; paddusw %%xmm6,%%xmm0;"
        "paddusw %%xmm6,%%xmm5; movaps %[scale],%%xmm6; pmulhuw %%xmm6,%%xmm5;"
        "pmulhuw %%xmm6,%%xmm0; paddusw %%xmm5,%%xmm4; paddusw %%xmm3,%%xmm0;"
        "movaps %%xmm4,%%xmm3; packuswb %%xmm0,%%xmm3; movaps %%xmm3,%[out]; 1:"
        :[out]"+m"(out):[solid]"m"(solid),[m]"m"(b.d[0]),CONSTANTS:"eax","cc");
    LANES(b,clamp(b.b[i]+mul255(a.b[i%4],b.b[i/4]),0,255)); VERIFY("add.a8",16);
}

// A short read at the end of a mapped page must not fault. Isolate the
// regression in a child so the old engine can still report the other cases.
static void word_at_boundary(int mm) {
    int pid, status=-1;
    asm volatile("int $0x80":"=a"(pid):"a"(2):"memory"); // fork
    if (!pid) {
        U8 *word=arena+4094;
        word[0]=0xef; word[1]=0xbe;
        int error;
        asm volatile("int $0x80":"=a"(error):"a"(91),"b"(arena+4096),"c"(4096):"memory"); // munmap
        U32 result;
        if (mm)
            asm volatile("pinsrw $0,(%1),%%mm1; movd %%mm1,%0; emms":"=r"(result):"r"(word):"memory");
        else
            asm volatile("pinsrw $0,(%1),%%xmm1; movd %%xmm1,%0":"=r"(result):"r"(word):"memory");
        asm volatile("int $0x80"::"a"(1),"b"(error || (U16)result!=0xbeef));
        __builtin_unreachable();
    }
    if (pid>0) {
        int waited;
        asm volatile("int $0x80":"=a"(waited):"a"(7),"b"(pid),"c"(&status),"d"(0):"memory"); // waitpid
        if (waited!=pid) status=-1;
    }
    current="page-end";
    check(mm?"mm.pinsrw":"pinsrw",0,(V){.d={status}},(V){0},4);
}

static void icon_row(void) {
    static const U8 first[]={162,255,255,246};
    U32 row[24];
    for (int i=0;i<24;i++) row[i]=(i<4?first[i]:239)*0x01010101u;
    current="24px";
    for (int offset=0;offset<4;offset++) {
        // Peel to the first aligned destination as in the scanline compositor.
        int head=(4-offset)%4;
        for(int i=head;i+4<=24;i+=4) {
            V src,dst,expected;
            memcpy(&src,row+i,16);
            for(int j=0;j<4;j++) dst.d[j]=0xff101010;
            expected=reference_over(src,dst,255);
            over(src.b,&dst,0);
            check("icon.over",i,dst,expected,16);
            if (i>=4) {
                for(int j=0;j<4;j++) dst.d[j]=0xff101010;
                V pad=bilinear(row[i],row[i],64,64);
                over(pad.b,&dst,1);
                check("icon.pad.over",i,dst,expected,16);
            }
        }
    }
}

void _start(void) {
    word_at_boundary(0);
    word_at_boundary(1);
    icon_row();
    static const U32 edges[]={0x00ef00ef,0x000000ef,0x80008000,0,~0u,0x7fff7fff,0x80808080,0x7f7f7f7f,0xefefefef,0xff101010,0x80000000,0x7fffffff};
    static const U32 shifts[]={0,1,7,8,15,16,31,32,63,64,255,256,257};
    for(int k=0;k<60;k++) {
        V a,b;
        for(int i=0;i<4;i++) {
            a.d[i]=k<12?edges[k]:random32();
            b.d[i]=k<12?edges[11-k]:random32();
        }
        if(k>=12 && k<25) b.q[0]=shifts[k-12];
        pixels(a,b,k);
        for(int form=0;form<5;form++) {
            current=forms[form];
            V src=form==1?a:b;
            integer(a,src,form,k);
            moves(a,src,form,k);
            V f,g,d,e;
            static const double edge[]={0.5,1.5,2.5,4,256,2147483648.,0.125,1,-0.0,0.0,-1.5,-2.5,__builtin_nan(""),__builtin_inf()};
            for(int i=0;i<4;i++) {
                double x=k<14?edge[k]:1+(a.w[i]%1024)*0.25;
                double y=k<14?edge[k^1]:1+(b.w[i]%1024)*0.25;
                f.f[i]=x; g.f[i]=y;
                if(i<2) {d.g[i]=x; e.g[i]=y;}
            }
            floating(f,form==1?f:g,form,k,1);
            floating(d,form==1?d:e,form,k,0);
        }
    }
    print("checks "); number(checks); print(", failures "); number(failed); print("\n");
    asm volatile("int $0x80"::"a"(1),"b"(failed!=0));
    __builtin_unreachable();
}
