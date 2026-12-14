// Read-only, file-hosted VeraCrypt PBKDF2-SHA512 volumes.
// XTS implemented by Botan. Never modify ciphertext or mount a filesystem.
#include "../Bridging/VolumeReader.h"
#include "../../../Vendor/Botan/botan_all.cpp"
#include <CommonCrypto/CommonKeyDerivation.h>
#include <sys/stat.h>
#include <unistd.h>
#include <set>
#include <string>
namespace {
using Bytes = Botan::secure_vector<uint8_t>;
using Pipeline = std::vector<std::unique_ptr<Botan::Cipher_Mode>>;
void check(bool ok) { if(!ok) throw std::invalid_argument("Invalid or unsupported volume"); }
uint32_t le(const Bytes &b,size_t i,int n=2) {
    uint32_t v=0;
    for(int k=n-1;k>=0;--k) v=v*256+b.at(i+k);
    return v;
}
uint64_t be(const Bytes &b,size_t i,int n=4) {
    uint64_t v=0;
    for(int j=0;j<n;++j) v=v*256+b.at(i+j);
    return v;
}
uint32_t crc(const Bytes &b,int at,int n) {
    uint32_t v=0xffffffff;
    for(int i=0;i<n;++i) {
        v ^= b.at(at+i);
        for(int j=0;j<8;++j) v=(v>>1)^((v&1)?0xedb88320:0);
    }
    return ~v;
}
Pipeline keys(std::string_view order,const uint8_t *raw) {
    Pipeline seq;
    for(size_t j=order.size();j>0;--j) {
        auto mode=Botan::Cipher_Mode::create_or_throw(
            order[j-1]=='A'?"AES-256/XTS":order[j-1]=='S'?"Serpent/XTS":"Twofish/XTS",
            Botan::Cipher_Dir::Decryption);
        Bytes key(64);
        std::copy_n(raw+32*(j-1),32,key.begin());
        std::copy_n(raw+32*(order.size()+j-1),32,key.begin()+32);
        mode->set_key(key);
        seq.push_back(std::move(mode));
    }
    return seq;
}
void decrypt(Pipeline &seq,Bytes &buf,uint64_t sector) {
    uint8_t iv[16]={};
    for(int i=0;i<8;++i) { iv[i]=sector&255; sector>>=8; }
    for(auto &mode:seq) { mode->start(iv,16); mode->finish(buf); }
}
struct Reader {
    int fd;
    Pipeline seq;
    uint64_t base=0,count=0,left=100000;
    Bytes raw(uint64_t offset) {
        Bytes data(512);
        check(left>0 && pread(fd,data.data(),512,offset)==512);
        --left;
        return data;
    }
    Bytes block(uint64_t sector) {
        check(sector<count);
        auto bytes=raw(512*(base+sector));
        decrypt(seq,bytes,base+sector);
        return bytes;
    }
    bool open(const uint8_t *password,size_t length,int pim) {
        struct stat info{};
        check(fstat(fd,&info)==0 && S_ISREG(info.st_mode) && info.st_size>262144 && info.st_size%512==0);
        const auto end=static_cast<uint64_t>(info.st_size);
        const uint64_t offsets[]={0,65536,end-131072,end-65536};
        for(auto pos:offsets) {
            auto header=raw(pos);
            Bytes derived(192);
            check(CCKeyDerivationPBKDF(kCCPBKDF2,reinterpret_cast<const char*>(password),length,header.data(),64,
              kCCPRFHmacAlgSHA512,pim?15000+1000*pim:500000,derived.data(),derived.size())==0);
            for(auto order:{"A","S","T","ST","TA","AS","STA","ATS"}) {
                auto probe=keys(order,derived.data());
                Bytes b(header.begin()+64,header.end());
                decrypt(probe,b,0);
                if(be(b,0)!=0x56455241 || be(b,188)!=crc(b,0,188) || be(b,8)!=crc(b,192,256)) continue;
                if(be(b,4,2)!=5 || be(b,60)!=0 || be(b,64)!=512) continue;
                const auto offset=be(b,44,8),size=be(b,52,8);
                if(offset<131072 || offset>end-131072 || offset%512 || size%512 ||
                   size==0 || size>end-131072-offset || be(b,36,8)!=size) continue;
                seq=keys(order,b.data()+192);
                base=offset/512; count=size/512;
                return true;
            }
        }
        return false;
    }
};
// Bound every chain traversal, allocation and offset. XTS has no MAC, so
// even a volume with a valid encrypted header contains untrusted metadata.
struct FAT {
    Reader &disk;
    void *ctx;
    VolumeFile receive;
    uint64_t reserved,root,rootSize,data,clusters,spc,bits,fatSize,remaining=32*1024*1024;
    int entries=0;
    std::set<uint32_t> seen;
    uint32_t next(uint32_t c) {
        const uint64_t byte=uint64_t(c)*bits/8;
        check(byte+(bits==32?4:2)<=fatSize*512);
        const auto sector=reserved+byte/512;
        auto raw=disk.block(sector);
        if(byte%512==511) raw.push_back(disk.block(sector+1).front());
        auto n=le(raw,byte%512,bits==32?4:2);
        if(bits==12) n=(c&1)?n>>4:n&4095;
        if(bits==32) n &= 0x0fffffff;
        if(n>=(bits==12?4088:bits==16?65528:0x0ffffff8)) return 0;
        check(n>=2 && n<clusters+2);
        return n;
    }
    Bytes chain(uint32_t c,uint32_t size,bool dir) {
        Bytes out;
        if(!dir && size==0) return out;
        do {
            check(c>=2 && c<clusters+2 && seen.insert(c).second);
            for(uint64_t j=0;j<spc;++j) {
                auto b=disk.block(data+uint64_t(c-2)*spc+j);
                out.insert(out.end(),b.begin(),b.end());
                if(!dir && out.size()>=size) { out.resize(size);return out; }
                check(!dir || out.size()<=1024*1024);
            }
            c=next(c);
        } while(c);
        check(dir);
        return out;
    }
    void directory(const Bytes &buf,std::u16string path,int depth) {
        check(depth<16);
        std::u16string name;
        int index=-1,checksum=0;
        for(size_t i=0;i+32<=buf.size();i+=32) {
            if(buf[i]==0) break;
            const auto attr=buf[i+11];
            if(buf[i]==0xe5) { name.clear();index=-1;continue; }
            if(attr==15) {
                int order=buf[i]&63;
                check(order>=1 && order<=20);
                if(buf[i]&64) { name.clear(); index=order;checksum=buf[i+13]; }
                check(index==order && checksum==buf[i+13]);
                --index;
                std::u16string tail;
                for(auto j:{1,3,5,7,9,14,16,18,20,22,24,28,30}) {
                    auto ch=le(buf,i+j);
                    if(ch==0 || ch==65535) break;
                    tail.push_back(ch);
                }
                name=tail+name;
                continue;
            }
            if((attr&8) || buf[i]=='.') { name.clear();index=-1;continue; }
            if(index==0) {
                int sum=0;
                for(int j=0;j<11;++j) sum=(((sum&1)<<7)+(sum>>1)+buf[i+j])&255;
                check(sum==checksum);
            } else {
                name.clear();
                for(int j=0;j<11;++j) if(buf[i+j]!=32) {
                    if(j==8) name.push_back('.');
                    name.push_back(buf[i+j]);
                }
            }
            index=-1;
            check(++entries<=2048 && name.size()<=255 && !name.empty() && name!=u"." && name!=u".." &&
                  name.find_first_of(u"/\\:")==std::u16string::npos);
            uint32_t c=le(buf,i+26);
            if(bits==32) c|=le(buf,i+20)<<16;
            auto full=path+name;
            if(attr&16) {
                directory(chain(c,0,true),full+u"/",depth+1);
            } else {
                auto size=le(buf,i+28,4);
                check(size<=remaining);
                remaining-=size;
                auto file=chain(c,size,false);
                auto units=std::vector<uint16_t>(full.begin(),full.end());
                check(receive(ctx,units.data(),units.size(),file.data(),size)==1);
            }
            name.clear();
        }
    }
    void read() {
        auto b=disk.block(0);
        check(le(b,510)==0xaa55 && le(b,11)==512);
        spc=b[13]; reserved=le(b,14);
        uint64_t total=le(b,19);
        if(!total) total=le(b,32,4);
        fatSize=le(b,22);
        if(!fatSize) fatSize=le(b,36,4);
        check(spc && !(spc&(spc-1)) && reserved && fatSize && (b[16]==1 || b[16]==2));
        root=reserved+fatSize*b[16];rootSize=(le(b,17)+15)/16;
        data=root+rootSize;
        check(total<=disk.count && total>data);
        clusters=(total-data)/spc;
        bits=clusters<4085?12:clusters<65525?16:32;
        check(clusters>0 && clusters<0x0ffffff0 && (bits==32)==(rootSize==0));
        Bytes base;
        if(bits==32) base=chain(le(b,44,4),0,true);
        else for(uint64_t i=0;i<rootSize;++i) {
            auto r=disk.block(root+i);
            base.insert(base.end(),r.begin(),r.end());
        }
        directory(base,u"",0);
    }
};
}
int VXReadVolume(int fd,const uint8_t *password,size_t length,int pim,void *context,VolumeFile receive) {
    try {
        check(password && length && length<=128 && pim>=0 && pim<=2048 && receive);
        Reader reader{fd,{}};
        check(reader.open(password,length,pim));
        FAT volume{reader,context,receive};
        volume.read();
        return 1;
    } catch(...) { return 0; }
}
