import sys
FP='addps addpd addss addsd subps subpd subss subsd mulps mulpd mulss mulsd divps divpd divss divsd minps minpd minss minsd maxps maxpd maxss maxsd sqrtps sqrtpd sqrtss sqrtsd andps andnps orps xorps andpd andnpd orpd xorpd unpcklps unpckhps unpcklpd unpckhpd movss movsd movaps movups movhlps movlhps cvtps2dq cvttps2dq cvtdq2ps cvtdq2pd cvtpd2ps cvtps2pd cvtpd2dq cvttpd2dq cvtss2sd cvtsd2ss movddup movshdup movsldup haddps'.split()
IN='paddb paddw paddd paddq paddsb paddsw paddusb paddusw psubb psubw psubd psubq psubsb psubsw psubusb psubusw pmullw pmulhw pmulhuw pmuludq pmaddwd pand pandn por pxor pcmpeqb pcmpeqw pcmpeqd pcmpgtb pcmpgtw pcmpgtd punpcklbw punpcklwd punpckldq punpcklqdq punpckhbw punpckhwd punpckhdq punpckhqdq packsswb packssdw packuswb pavgb pavgw pminub pmaxub pminsw pmaxsw psadbw psllw pslld psllq psrlw psrld psrlq psraw psrad movdqa movdqu movq'.split()
IMM=[(o,i) for o in ('shufps','pshufd','pshuflw','pshufhw') for i in (0,0x1b,0x4e,0xb1,0xe4,0x88,0xdd,0x44,0xee,0x93,0x55,0xf5,0xa0,0x50,0xfa)]+[('shufpd',i) for i in range(4)]+[(o,i) for o in('cmpps','cmppd','cmpss','cmpsd') for i in range(8)]
SH=[(o,i) for o in('psllw','pslld','psllq','psrlw','psrld','psrlq','psraw','psrad','pslldq','psrldq') for i in(0,1,4,7,8,12,15,16,31,33)]
o=['''#include <stdio.h>
#include <string.h>
typedef unsigned char B; int J[256]; int sigsetjmp(int*,int)__attribute__((returns_twice)); void siglongjmp(int*,int)__attribute__((noreturn)); void*signal(int,void*); static void ill(int s){siglongjmp(J,1);} typedef struct{B b[16];}__attribute__((aligned(16))) V;
static void out(const char*n,V*v,int k){printf("%s %d ",n,k);for(int i=0;i<16;i++)printf("%02x",v->b[i]);puts("");}
int main(){ signal(4,ill); signal(11,ill); signal(8,ill); float f[8][4]={{-10,-35,-20,-55},{1.5,2.25,-3.5,1e9},{0,-0.0,1,4},{0.1,0.2,0.3,0.4},{30000,-30000,255.5,-1.5},{2.5,3.5,-2.5,0.5},{7,8,9,10},{1e-9,3e9,-3e9,100}}; double d[4][2]={{1.5,-2.25},{3e9,-7.5},{0.1,1e200},{4,-0.0}}; V in[16]; memset(in,0,sizeof in); for(int i=0;i<8;i++)memcpy(in+i,f[i],16); for(int i=0;i<4;i++)memcpy(in+8+i,d[i],16); unsigned s=1; for(int i=12;i<16;i++)for(int j=0;j<16;j++){s=s*1103515245+12345;in[i].b[j]=s>>16;} memset(in[15].b,0,16); in[15].b[0]=5;
''']
def two(n,asm): 
    o.append(f'for(int k=0;k<16;k++){{V a=in[k],b=in[(k*5+1)%16],r=a; __asm__ volatile("movdqa %1,%%xmm1\\n movdqa %2,%%xmm2\\n {asm} %%xmm2,%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a),"m"(b):"xmm1","xmm2"); out("{n}.r",&r,k);')
def mem(n,asm): o.append(f'__asm__ volatile("movdqa %1,%%xmm1\\n {asm} %2,%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a),"m"(b):"xmm1"); out("{n}.m",&r,k);}}')
nomem={'movhlps','movlhps'}
for n in FP+IN:
    two(n,n)
    if n in nomem: o.append('}')
    else: mem(n,n)
for n,i in IMM: two(f'{n}${i}',f'{n} ${i},'); mem(f'{n}${i}',f'{n} ${i},')
for n,i in SH: o.append(f'for(int k=0;k<16;k++){{V a=in[k],r; __asm__ volatile("movdqa %1,%%xmm1\\n {n} ${i},%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a):"xmm1"); out("{n}${i}.i",&r,k);}}')
for n in 'movlps movhps movlpd movhpd'.split():
    o.append(f'for(int k=0;k<16;k++){{V a=in[k],b=in[(k*5+1)%16],r=b; __asm__ volatile("movdqa %1,%%xmm1\\n {n} %2,%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a),"m"(b):"xmm1"); out("{n}.l",&r,k); r=b; __asm__ volatile("movdqa %1,%%xmm1\\n {n} %%xmm1,%0":"+m"(r):"m"(a):"xmm1"); out("{n}.s",&r,k);}}')
for n in 'movss movsd movd movq movups movdqu'.split(): o.append(f'for(int k=0;k<16;k++){{V a=in[k],r=in[(k*5+1)%16]; __asm__ volatile("movdqa %1,%%xmm1\\n {n} %%xmm1,%0":"+m"(r):"m"(a):"xmm1"); out("{n}.s",&r,k);}}')
for n in 'movd cvtsi2ss cvtsi2sd'.split(): o.append(f'for(int k=0;k<16;k++){{V a=in[k],r; int g=k*77777777-5; __asm__ volatile("movdqa %1,%%xmm1\\n {n} %2,%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a),"r"(g):"xmm1"); out("{n}.g",&r,k);}}')
for n in 'cvtss2si cvtsd2si cvttss2si cvttsd2si movmskps movmskpd pmovmskb movd'.split(): o.append(f'for(int k=0;k<16;k++){{V a=in[k],r;memset(&r,0,16); int g; __asm__ volatile("movdqa %1,%%xmm1\\n {n} %%xmm1,%0":"=r"(g):"m"(a):"xmm1"); memcpy(&r,&g,4); out("{n}.x",&r,k);}}')
for n in 'ucomiss ucomisd comiss comisd'.split(): o.append(f'for(int k=0;k<16;k++){{V a=in[k],b=in[(k*5+1)%16],r;memset(&r,0,16); B g[3]; __asm__ volatile("movdqa %3,%%xmm1\\n {n} %4,%%xmm1\\n setc %0\\n setz %1\\n setp %2":"=m"(g[0]),"=m"(g[1]),"=m"(g[2]):"m"(a),"m"(b):"xmm1","cc"); memcpy(&r,g,3); out("{n}.f",&r,k);}}')
for i in range(8): o.append(f'for(int k=0;k<16;k++){{V a=in[k],r;memset(&r,0,16); int g=0x1234abcd; __asm__ volatile("movdqa %1,%%xmm1\\n pinsrw ${i},%2,%%xmm1\\n movdqa %%xmm1,%0":"=m"(r):"m"(a),"r"(g):"xmm1"); out("pinsrw{i}",&r,k); __asm__ volatile("movdqa %1,%%xmm1\\n pextrw ${i},%%xmm1,%0":"=r"(g):"m"(a):"xmm1"); memcpy(&r,&g,4); out("pextrw{i}",&r,k);}}')
o.append('return 0;}')
import re
q='\n'.join(o); head,_,rest=q.partition('in[15].b[0]=5;\n')
# every test on its own, so that a missing instruction is only that
rest=re.sub(r'(?m)^(for\(int k=0;k<16;k\+\+\)\{)',r'\1if(sigsetjmp(J,1))continue;',rest)
open(sys.argv[1],'w').write((head+'in[15].b[0]=5;\n'+rest).replace('#include <string.h>','#include <string.h>\n#include <stdlib.h>' if 0 else '#include <string.h>'))
