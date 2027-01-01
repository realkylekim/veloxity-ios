"""Writes a C program that runs the integer and x87 instructions on fixed inputs and prints result and flags.
Built once for this Mac (x86_64, run by Rosetta) and once for the guest, the two outputs have to be the same."""
import sys
V=[0,1,2,3,7,0x7f,0x80,0xff,0x100,0x7fff,0x8000,0xffff,0x10000,0x7fffffff,0x80000000,0x80000001,0xffffffff,0x12345678,0xdeadbeef,0xfffffffe]
CF,PF,AF,ZF,SF,OF=1,4,16,64,128,2048; ALL=CF|PF|AF|ZF|SF|OF
o=['#include <stdio.h>','typedef unsigned char B; int J[256]; int sigsetjmp(int*,int)__attribute__((returns_twice)); void siglongjmp(int*,int)__attribute__((noreturn)); void*signal(int,void*); static void ill(int s){siglongjmp(J,1);}',
'#ifdef __x86_64__\n#define PF "pushfq\\n popq %%rdx\\n"\n#define SF "pushq %%rdx\\n popfq\\n"\n#else\n#define PF "pushfl\\n popl %%edx\\n"\n#define SF "pushl %%edx\\n popfl\\n"\n#endif',
'static unsigned in[]={'+','.join(map(hex,V))+'};','#define N %d'%len(V),
'static void out(const char*n,int i,int j,unsigned a,unsigned b,unsigned f){static const char*l;if(n!=l){fflush(0);l=n;}printf("%s %d,%d %08x:%08x:%03x\\n",n,i,j,a,b,f);}','int main(){signal(4,ill);signal(11,ill);signal(8,ill);']
def t(name,asm,mask,carry=0,pre=''):
    # eax = first, ecx = second, ebx = third; the flags go in and come out through edx
    o.append(f'for(int i=0;i<N;i++)for(int j=0;j<N;j++){{if(sigsetjmp(J,1)){{puts("{name} trap");continue;}} unsigned a=in[i],c=in[j],b=in[(i+j)%N]; unsigned long f={2|carry}; __asm__ volatile(SF "{asm}\\n" PF :"+a"(a),"+c"(c),"+b"(b),"+d"(f)::"cc"); out("{name}",i,j,a,c^b,f&{mask});}}')
for c in (0,1):
    for n in 'add adc sub sbb cmp and or xor test'.split():
        m=ALL&~AF if n in('and','or','xor','test') else ALL
        for s,r,q in(('b','%%al','%%cl'),('w','%%ax','%%cx'),('l','%%eax','%%ecx')): t(f'{n}{s}{c}',f'{n}{s} {q},{r}',m,c)
        t(f'{n}hi{c}',f'{n}b %%ch,%%ah',m,c)
    for n in 'inc dec neg not'.split():
        for s,r in(('b','%%al'),('w','%%ax'),('l','%%eax')): t(f'{n}{s}{c}',f'{n}{s} {r}',ALL,c)
for n in 'shl shr sar rol ror rcl rcr'.split():
    for s,r in(('b','%%al'),('w','%%ax'),('l','%%eax')):
        for k in(1,3,7,31): t(f'{n}{s}${k}',f'{n}{s} ${k},{r}',(CF|(OF if k==1 else 0)|((PF|ZF|SF) if n[0]=='s' else 0)) if not(s!='l' and k>8*{"b":1,"w":2,"l":4}[s]-1) else ((PF|ZF|SF) if n[0]=='s' else 0),1)
        t(f'{n}{s}.cl',f'{n}{s} %%cl,{r}',(PF|ZF|SF) if n[0]=='s' else 0,1)
for n in 'shld shrd'.split():
    for k in(1,5,31): t(f'{n}${k}',f'{n}l ${k},%%ecx,%%eax',CF|PF|ZF|SF)
    t(f'{n}.cl',f'{n}l %%cl,%%ebx,%%eax',PF|ZF|SF)
for s,r,q in(('w','%%ax','%%cx'),('l','%%eax','%%ecx')): 
    t(f'imul2{s}',f'imul{s} {q},{r}',CF|OF); t(f'imul3{s}',f'imul{s} $-77,{q},{r}',CF|OF); t(f'imul3b{s}',f'imul{s} $300,{q},{r}',CF|OF)
    for n in 'bt bts btr btc'.split(): t(f'{n}{s}',f'{n}{s} {q},{r}',CF); t(f'{n}{s}i',f'{n}{s} $9,{r}',CF)
    for n in 'bsf bsr'.split(): t(f'{n}{s}',f'test{s} {q},{q}\\n jz 1f\\n {n}{s} {q},{r}\\n 1:',ZF)
for s,r in(('b','%%cl'),('w','%%cx'),('l','%%ecx')):
    for n in 'mul imul'.split(): t(f'{n}1{s}',f'{n}{s} {r}\\n movl %%edx,%%ebx',CF|OF)
    for n in 'div idiv'.split(): t(f'{n}{s}',f'xorl %%edx,%%edx\\n {"movzbl %%al,%%eax" if s=="b" else ""}\\n {n}{s} {r}\\n movl %%edx,%%ebx',0); t(f'{n}{s}x',f'cltd\\n {"cbtw" if s=="b" else ""}\\n {n}{s} {r}\\n movl %%edx,%%ebx',0)
for s,r,q in(('b','%%al','%%bl'),('w','%%ax','%%bx'),('l','%%eax','%%ebx')):
    t(f'xadd{s}',f'xadd{s} %%c{q[3]}{q[4:]},{r}'.replace('%%cbl','%%cl') if 0 else f'xadd{s} {q},{r}',ALL); t(f'cmpxchg{s}',f'cmpxchg{s} {q},{r.replace("a","c")}',ALL); t(f'xchg{s}',f'xchg{s} {q},{r}',0)
for n in 'cbtw cwtl bswap movsbl movzbl movswl movzwl cwtd cltd'.split():
    a={'bswap':'bswapl %%eax','movsbl':'movsbl %%cl,%%eax','movzbl':'movzbl %%ch,%%eax','movswl':'movswl %%cx,%%eax','movzwl':'movzwl %%cx,%%eax','cwtd':'cwtd\\n movl %%edx,%%ebx','cltd':'cltd\\n movl %%edx,%%ebx'}.get(n,n); t(n,a,0)
for n in 'o no b ae e ne be a s ns p np l ge le g'.split(): t('set'+n,f'cmpl %%ecx,%%eax\\n set{n} %%bl\\n cmov{n}l %%ecx,%%eax',0); t('j'+n,f'subl %%ecx,%%eax\\n j{n} 1f\\n movl $5,%%ebx\\n 1:',0); t('i'+n,f'testl %%ecx,%%eax\\n j{n} 1f\\n movl $5,%%ebx\\n 1:',0); t('c'+n,f'incl %%eax\\n set{n} %%bl\\n shll $1,%%ecx\\n set{n} %%bh',0,1)
for n in 'sahf lahf clc stc cmc'.split(): t(n,n,CF|PF|AF|ZF|SF,1)
t('lea','leal 5(%%eax,%%ecx,4),%%ebx\\n leal (%%ebx,%%ebx,8),%%ecx',ALL)
D='0.0,-0.0,1.0,-1.5,0.1,2.5,-2.5,1e10,-3e9,4294967296.0,1.8446744073709552e19,1e300,1e-310,0.5,1.0/0.0,0.0/0.0*-1'
o.append('static double d[]={'+D+'}; for(int i=0;i<16;i++)for(int j=0;j<16;j++){ double a=d[i],b=d[j],r; unsigned*u=(unsigned*)&r; long long q; unsigned*w=(unsigned*)&q; unsigned short s; float g; int k;')
for n in 'faddp fmulp fsubp fsubrp fdivp fdivrp'.split(): o.append(f'if(!sigsetjmp(J,1)){{__asm__ volatile("fldl %1\\n fldl %2\\n {n} %%st,%%st(1)\\n fstpl %0":"=m"(r):"m"(a),"m"(b)); if(r!=r)u[1]&=0x7fffffff; out("{n}",i,j,u[1],u[0],0);}}')
for n in 'fsqrt fabs fchs frndint fld1 fldz fldpi fldl2e fldln2 fldlg2 fldl2t'.split(): o.append(f'if(!sigsetjmp(J,1)){{__asm__ volatile("fldl %1\\n {n}\\n fstpl %0\\n fninit":"=m"(r):"m"(a)); if(r!=r)u[1]&=0x7fffffff; out("{n}",i,j,u[1],u[0],0);}}')
for n in 'fprem fprem1 fscale fpatan fyl2x'.split(): o.append(f'if(!sigsetjmp(J,1)){{__asm__ volatile("fldl %1\\n fldl %2\\n {n}\\n fstpl %0\\n fninit":"=m"(r):"m"(b),"m"(a)); if(r!=r)u[1]&=0x7fffffff; out("{n}",i,j,u[1],u[0]&~15u,0);}}')
o.append('__asm__ volatile("fldl %1\\n fistpll %0\\n fninit":"=m"(q):"m"(a)); out("fistpll",i,j,w[1],w[0],0); __asm__ volatile("fldl %1\\n fistpl %0\\n fninit":"=m"(k):"m"(a)); out("fistpl",i,j,k,0,0); __asm__ volatile("fldl %1\\n fstps %0":"=m"(g):"m"(a)); if(g==g)out("fstps",i,j,*(unsigned*)&g,0,0);')
o.append('unsigned short cw=0x0f7f; __asm__ volatile("fldcw %2\\n fldl %1\\n fistpll %0\\n fninit":"=m"(q):"m"(a),"m"(cw)); out("fistcut",i,j,w[1],w[0],0);')
o.append('__asm__ volatile("fldl %2\\n fldl %1\\n fucompp\\n fnstsw %0":"=a"(s):"m"(a),"m"(b)); out("fucompp",i,j,s&0x4500,0,0); unsigned char z[3]; __asm__ volatile("fldl %4\\n fldl %3\\n fucomip %%st(1),%%st\\n setc %0\\n setz %1\\n setp %2\\n fstp %%st(0)":"=m"(z[0]),"=m"(z[1]),"=m"(z[2]):"m"(a),"m"(b)); out("fucomip",i,j,z[0]*4+z[1]*2+z[2],0,0);}')
o.append('return 0;}')
open(sys.argv[1],'w').write('\n'.join(o))
