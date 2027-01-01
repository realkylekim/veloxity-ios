// What a program holds in its registers has to be the same after a signal as before it, wherever the signal came.
// A second process sends signals as fast as it can. The handler uses every flag and register for itself. Freestanding i386.
typedef unsigned U32;
static int call(int n,int a,int b,int c,int d) { int r; asm volatile("int $0x80":"=a"(r):"a"(n),"b"(a),"c"(b),"d"(c),"S"(d):"memory"); return r; }
static void print(const char *s) { int n=0; while (s[n]) n++; call(4,1,(int)s,n,0); }
static void number(U32 x) { char b[12]={0}, *p=b+11; do { *--p='0'+x%10; x/=10; } while (x); print(p); }
void *memset(void *d,int c,U32 n) { for (U32 i=0;i<n;i++) ((char*)d)[i]=c; return d; }

static volatile U32 came, bent;
static volatile int mode;
static const U32 ones[4] __attribute__((aligned(16)))={0x5a5a5a5a,0x5a5a5a5a,0x5a5a5a5a,0x5a5a5a5a};
static void hand(int sig) {
    U32 flags; unsigned short word;
    asm volatile("pushfl; popl %0; fnstcw %1":"=r"(flags),"=m"(word));
    // It begins with a clean slate: strings run forward, the coprocessor is as after its start.
    if (flags & 0x400 || word != 0x37f) bent++;
    came++;
    asm volatile("movdqa %0,%%xmm0; movdqa %0,%%xmm1; movdqa %0,%%xmm2; movdqa %0,%%xmm3; movdqa %0,%%xmm4; movdqa %0,%%xmm5; movdqa %0,%%xmm6; movdqa %0,%%xmm7"::"m"(ones[0]));
    asm volatile("fldpi; fldpi; fldl2e; fldpi; fmulp; movw $0xc7f,%0; fldcw %0":"=m"(word));
    // Ends with every flag the other way round than the program under it has them.
    if (mode) asm volatile("movl $0x7fffffff,%%eax; addl $1,%%eax; stc":::"eax","cc");
    else asm volatile("movl $1,%%eax; addl $1,%%eax; clc":::"eax","cc");
}
// The kernel puts its own way back on the stack. `sig` is all that the handler takes.
struct act { void (*hand)(int); unsigned long flags; void *back; U32 mask[2]; };

static U32 carry, over, direction, vector, stack, control;
static void flags(void) {
    for (int n=0;n<2000;n++) {
        U32 bad=0;
        // Jumps end a block, and a signal comes in between two of them. The second one needs what the comparison left.
        asm volatile("xorl %%ecx,%%ecx; cmpb $1,%%cl; je 8f; jbe 1f; 8: incl %0; 1:"
                     "cmpb $1,%%cl; je 8f; jb 1f; 8: incl %0; 1:"
                     "cmpb $1,%%cl; je 8f; jp 2f; 2: jc 1f; 8: incl %0; 1:":"+r"(bad)::"ecx","cc");
        if (!mode) carry+=bad;
        bad=0;
        asm volatile("movl $0x7fffffff,%%ecx; addl $1,%%ecx; je 8f; jp 2f; 2: jo 1f; 8: incl %0; 1:"
                     "movl $0x7fffffff,%%ecx; addl $1,%%ecx; je 8f; jp 2f; 2: jno 8f; jmp 1f; 8: incl %0; 1:":"+r"(bad)::"ecx","cc");
        if (!mode) over+=bad;
        bad=0;
        // The same with the flags clear while the handler leaves them set.
        asm volatile("movl $3,%%ecx; cmpl $2,%%ecx; je 8f; jp 2f; 2: jnc 1f; 8: incl %0; 1:"
                     "cmpl $2,%%ecx; je 8f; jp 2f; 2: jno 1f; 8: incl %0; 1:":"+r"(bad)::"ecx","cc");
        if (mode) carry+=bad;
    }
}
static void others(void) {
    static U32 mine[4] __attribute__((aligned(16)))={1,2,3,4}, got[4] __attribute__((aligned(16)));
    static unsigned short word=0xb7f, after; static double sum; static char text[8]="abcdefg", copy[8];
    asm volatile("movdqa %1,%%xmm3; movdqa %1,%%xmm7; fldcw %2; fld1; fld1; movl $3000,%%ecx; 1: jmp 2f; 2: decl %%ecx; jnz 1b;"
                 "pcmpeqd %%xmm7,%%xmm3; movdqa %%xmm3,%0; faddp; fstpl %3; fnstcw %4"
                 :"=m"(got),"+m"(mine),"+m"(word),"=m"(sum),"=m"(after)::"ecx","cc");
    if ((got[0]&got[1]&got[2]&got[3])!=~0u) vector++;
    if (sum!=2.0) stack++;
    if (after!=word) control++;
    asm volatile("movdqa %1,%%xmm5; movl $3000,%%ecx; 1: jmp 2f; 2: decl %%ecx; jnz 1b; movdqa %%xmm5,%0":"=m"(got),"+m"(mine)::"ecx","cc");
    for (int i=0;i<4;i++) if (got[i]!=mine[i]) { vector++; break; }
    unsigned short plain=0x37f; asm volatile("fldcw %0"::"m"(plain));
    char *from=text+7, *to=copy+7;
    asm volatile("std; movl $400,%%ecx; 1: jmp 2f; 2: decl %%ecx; jnz 1b; movl $8,%%ecx; rep movsb; cld":"+S"(from),"+D"(to)::"ecx","cc","memory");
    // Forward it writes elsewhere, so only the way it went is looked at.
    for (int i=0;i<7;i++) if (copy[i]!=text[i]) { direction++; break; }
    for (int i=0;i<8;i++) copy[i]=0;
}
static void rest(void) { for (volatile int i=0;i<300;i++) { } }
static void run(int seconds) {
    struct act act; memset(&act,0,sizeof act); act.hand=hand; act.flags=0x10000000 /* restart */;
    call(174,10,(int)&act,0,8);
    act.flags|=4; call(174,12,(int)&act,0,8);              // the same with the long frame
    int me=call(20,0,0,0,0), child=call(2,0,0,0,0);
    if (child==0) for (;;) { if (call(37,me,10,0,0)<0) call(1,0,0,0,0); rest(); call(37,me,12,0,0); rest(); }
    int start=call(13,0,0,0,0);
    while (call(13,0,0,0,0)-start<seconds) { mode=!mode; flags(); others(); }
    call(37,child,9,0,0);
}
void begin(void) {
    asm volatile("andl $-16,%esp");
    run(4);
    number(came); print(" signals; wrong: carry "); number(carry); print(", overflow "); number(over); print(", direction "); number(direction);
    print(", vectors "); number(vector); print(", x87 "); number(stack); print(", control word "); number(control); print(", start of handler "); number(bent); print("\n");
    U32 all=carry+over+direction+vector+stack+control+bent; print(all||came<100?"FAIL\n":"PASS\n");
    call(1,all||came<100?1:0,0,0,0);
}
asm(".globl _start\n_start: xorl %ebp,%ebp\n andl $-16,%esp\n call begin\n hlt");
