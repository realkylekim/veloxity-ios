import Foundation

/// Dot OS ships Python in its core image. Send only the part needed for this operation.
enum GuestFilesGuest {
    static func source(_ operation:String) -> Data {
        let body = switch operation {
        case "list","search": browse
        case "recent": recent
        case "applications": applications
        case "computer","network","usage": volumes
        case "trashList","trash","restore","empty","erase": mutations + "\n" + trash
        default: mutations + "\n" + transfers
        }
        return Data([common,body,finish].joined(separator:"\n").utf8)
    }
    // FF cannot occur in UTF-8. A complete record can arrive across any number of reads.
    private static let common = #"""
import os, sys, stat, errno
from os.path import join, dirname, basename, realpath
home = os.environ['HOME']
share = join(home,'.local','share')
def emit(*fields):
    data = '\0'.join(map(str,fields)).encode('utf8')
    sys.stdout.buffer.write(data + b'\xff')
def fail(n,path):
    raise OSError(n,os.strerror(n),path)
def exists(path,fd=None):
    try: os.lstat(path,dir_fd=fd)
    except FileNotFoundError: return False
    return True
def absolute(path):
    if not path.startswith('/') or '..' in path.split('/'): fail(errno.EINVAL,path)
    return os.path.normpath('/' + path.lstrip('/'))
def item(path,original='',deleted='',info=''):
    s = os.lstat(path)
    mode = s.st_mode
    target,broken = '',0
    if stat.S_ISLNK(mode):
        kind,target = 'link',os.readlink(path)
        try: os.stat(path)
        except OSError as e:
            if e.errno in (errno.ENOENT,errno.ENOTDIR,errno.ELOOP): broken = 1
            elif e.errno not in (errno.EACCES,errno.EPERM): raise
    elif stat.S_ISDIR(mode): kind = 'folder'
    elif stat.S_ISREG(mode): kind = 'file'
    else: kind = 'other'
    readable = os.access(path,os.R_OK | (os.X_OK if kind == 'folder' else 0))
    emit('item',path,kind,s.st_size,s.st_mtime,target,broken,int(readable),original,deleted,info)
def read(path,limit):
    before = os.lstat(path)
    if not stat.S_ISREG(before.st_mode): fail(errno.EINVAL,path)
    with open(path,'rb',opener=lambda p,f:os.open(p,f|os.O_NONBLOCK|os.O_NOFOLLOW)) as f:
        if not os.path.samestat(before,os.fstat(f.fileno())): fail(errno.EPERM,path)
        data = f.read(limit+1)
        if len(data) > limit: fail(errno.EFBIG,path)
        return data
"""#
    private static let finish = #"""
try:
    fields = sys.stdin.buffer.read().decode('utf8').split('\0')
    if fields[-2:] != ['end','']: fail(errno.EINVAL,'stdin')
    main(fields[0],*fields[1:-2])
    emit('done')
except OSError as e:
    code = errno.errorcode.get(e.errno,'EIO')
    sys.stderr.write(code + '\0' + str(e))
    sys.exit(1)
except Exception as e:
    sys.stderr.write('EIO\0' + str(e))
    sys.exit(1)
"""#
    private static let browse = #"""
def main(op,path,text='',limit='0'):
    path = absolute(path)
    if op == 'list':
        with os.scandir(path) as entries:
            for e in entries: item(e.path)
        return
    left,needle = int(limit),text.casefold()
    if not needle: return
    pending = [path]
    while pending:
        with os.scandir(pending.pop()) as entries:
            for e in entries:
                if needle in e.name.casefold():
                    item(e.path)
                    sys.stdout.buffer.flush()
                    left -= 1
                    if left == 0: return
                if e.is_dir(follow_symlinks=False) and e.path not in ('/proc','/sys','/dev'):
                    if len(pending) >= 50000: fail(errno.E2BIG,path)
                    pending.append(e.path)
"""#
    private static let applications = #"""
def main(op,language):
    import re,shutil
    locale,_,modifier = language.partition('@')
    base = locale.replace('-','_').split('.')[0]
    short = base.split('_')[0]
    locales = ([base+'@'+modifier] if modifier else []) + [base]
    locales += ([short+'@'+modifier] if modifier else []) + [short]
    desktops = set(os.environ.get('XDG_CURRENT_DESKTOP','').split(':')) - {''}
    seen = set()
    def error(e): raise e
    def unescape(value):
        return re.sub(r'\\([sntr\\])',lambda m: {'s':' ','n':'\n','t':'\t','r':'\r','\\':'\\'}[m[1]],value)
    for root in (join(share,'applications'),'/usr/local/share/applications','/usr/share/applications'):
        if not exists(root): continue
        for folder,dirs,names in os.walk(root,onerror=error):
            dirs.sort()
            for name in sorted(names):
                if not name.endswith('.desktop'): continue
                path = join(folder,name)
                key = os.path.relpath(path,root).replace('/','-')
                if key in seen: continue
                seen.add(key)
                if not os.path.isfile(path): continue
                values,active = {},False
                try:
                    raw = read(realpath(path),1048576)
                    if b'[Desktop Entry]' not in raw: continue
                    text = raw.decode('utf8')
                    if '\0' in text: fail(errno.EINVAL,path)
                except (OSError,UnicodeError) as e:
                    emit('warning',path,str(e))
                    continue
                for line in text.split('\n'):
                    line = line.strip()
                    if line.startswith('['): active = line == '[Desktop Entry]'
                    elif active and '=' in line and not line.startswith('#'):
                        k,v = line.split('=',1)
                        values[k.strip()] = unescape(v.strip())
                def get(k): return values.get(k,'')
                def localized(k): return next((get(k+'['+l+']') for l in locales if get(k+'['+l+']')),get(k))
                if get('Type') != 'Application' or not get('Name'): continue
                if not get('Exec') and get('DBusActivatable') != 'true': continue
                if any(get(k).lower() == 'true' for k in ('Hidden','NoDisplay')): continue
                if 'OnlyShowIn' in values and not desktops.intersection(get('OnlyShowIn').split(';')): continue
                if desktops.intersection(get('NotShowIn').split(';')): continue
                if get('TryExec') and not shutil.which(get('TryExec')): continue
                emit('app',key,localized('Name'),localized('Icon'),localized('Comment'),get('Categories'))
"""#
    private static let recent = #"""
def main(op):
    path = join(share,'recently-used.xbel')
    if not exists(path): return
    import xml.parsers.expat as expat
    from urllib.parse import urlsplit,unquote
    parser = expat.ParserCreate()
    def reject(*args): fail(errno.EINVAL,path)
    parser.StartDoctypeDeclHandler = parser.EntityDeclHandler = parser.ExternalEntityRefHandler = reject
    files = {}
    def start(tag,attrs):
        if tag != 'bookmark': return
        href = attrs.get('href','')
        if not href.lower().startswith('file:/'): return
        try:
            url = urlsplit(href)
            if url.netloc.lower() not in ('','localhost'): return
            p = unquote(url.path,errors='strict')
        except ValueError: return
        if '\0' in p or not p.startswith('/') or '..' in p.split('/'): return
        when = attrs.get('visited') or attrs.get('modified') or attrs.get('added','')
        files[p] = max(when,files.get(p,''))
    parser.StartElementHandler = start
    parser.Parse(read(path,4<<20),True)
    for p in sorted(files,key=files.get,reverse=True):
        try: os.stat(p)
        except (FileNotFoundError,NotADirectoryError): continue
        item(p)
"""#
    private static let volumes = #"""
def space(path):
    s = os.statvfs(path)
    return (s.f_blocks-s.f_bfree)*s.f_frsize,s.f_blocks*s.f_frsize
def main(op,path='/'):
    if op == 'usage':
        emit('space',*space(absolute(path)))
        return
    mounts = {'/':''} if op == 'computer' else {}
    if exists('/proc/mounts'):
        import re
        network = {'nfs','nfs4','cifs','smbfs','smb3','sshfs','fuse.sshfs','davfs','davfs2','fuse.davfs','ceph','glusterfs','fuse.glusterfs','9p','afs'}
        with open('/proc/mounts',encoding='utf8') as f:
            for line in f:
                device,point,kind = line.split()[:3]
                if op == 'network' and kind not in network: continue
                if kind in ('devpts','proc','sysfs','tmpfs','devtmpfs','cgroup','cgroup2','mqueue','debugfs','securityfs','tracefs','autofs','pstore','bpf','ramfs','fusectl','configfs','binfmt_misc'): continue
                p = re.sub(r'\\([0-7]{3})',lambda m: chr(int(m[1],8)),point)
                if p.startswith('/'): mounts[p] = kind
    for p,kind in mounts.items():
        if stat.S_ISDIR(os.stat(p).st_mode): emit('volume',p,kind,*space(p),int(os.access(p,os.R_OK|os.X_OK)))
"""#
    private static let mutations = #"""
def leaf(name):
    if not name or '/' in name or name in ('.','..'): fail(errno.EINVAL,name)
    return name
def source(path):
    p = absolute(path)
    if p in ('/',home) or home.startswith(p+'/'): fail(errno.EPERM,p)
    return p
def descend(fd,name,before):
    # The guest kernel can follow a link despite O_NOFOLLOW. Check both sides of open.
    if stat.S_ISLNK(before.st_mode): fail(errno.ELOOP,name)
    if not stat.S_ISDIR(before.st_mode): fail(errno.ENOTDIR,name)
    child = os.open(name,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=fd)
    if os.path.samestat(before,os.fstat(child)): return child
    os.close(child)
    fail(errno.EPERM,name)
def parent(path):
    # Pin each ancestor before touching its children, even if a link changes mid-operation.
    fd = os.open('/',os.O_RDONLY|os.O_DIRECTORY)
    try:
        for part in dirname(path).split('/'):
            if part:
                child = descend(fd,part,os.lstat(part,dir_fd=fd))
                os.close(fd)
                fd = child
        return fd
    except BaseException:
        os.close(fd)
        raise
def remove_at(fd,name):
    before = os.lstat(name,dir_fd=fd)
    if stat.S_ISDIR(before.st_mode):
        child = descend(fd,name,before)
        try:
            for part in os.listdir(child): remove_at(child,part)
        finally: os.close(child)
        os.rmdir(name,dir_fd=fd)
    else: os.unlink(name,dir_fd=fd)
def remove(path):
    fd = parent(path)
    try: remove_at(fd,leaf(basename(path)))
    finally: os.close(fd)
def unlink(path):
    fd = parent(path)
    try: os.unlink(leaf(basename(path)),dir_fd=fd)
    finally: os.close(fd)
def directory(path): return stat.S_ISDIR(os.lstat(path).st_mode)
def candidate(path,number,folder):
    if number == 1: return path
    base,ext = (path,'') if folder else os.path.splitext(path)
    return base+' '+str(number)+ext
def reserve(path,folder,policy,fd=None):
    for n in range(1,10001):
        target = candidate(path,n,folder)
        try:
            # A dangling symlink can also bypass O_EXCL on this guest.
            if exists(target,fd): fail(errno.EEXIST,target)
            if folder: os.mkdir(target,dir_fd=fd)
            else: os.close(os.open(target,os.O_CREAT|os.O_EXCL|os.O_WRONLY,0o666,dir_fd=fd))
            return target
        except FileExistsError:
            if policy != 'keepBoth': raise
    fail(errno.EEXIST,path)
def publish(src,dest,policy):
    # Reserve the name before renaming so two windows cannot both claim it.
    folder,src_fd = directory(src),parent(src)
    try:
        dest_fd = parent(dest)
        try:
            name = reserve(leaf(basename(dest)),folder,policy,dest_fd)
            try: os.rename(basename(src),name,src_dir_fd=src_fd,dst_dir_fd=dest_fd)
            except OSError:
                (os.rmdir if folder else os.unlink)(name,dir_fd=dest_fd)
                raise
            return join(dirname(dest),name)
        finally: os.close(dest_fd)
    finally: os.close(src_fd)
"""#
    private static let transfers = #"""
def weight(path):
    s = os.lstat(path)
    if stat.S_ISDIR(s.st_mode):
        return 1+sum(weight(join(path,c)) for c in os.listdir(path))
    if stat.S_ISREG(s.st_mode): return 1+s.st_size
    if stat.S_ISLNK(s.st_mode): return 1
    fail(errno.ENOTSUP,path)
def copy(src,dest,policy,progress):
    def put(a,b):
        s = os.lstat(a)
        if stat.S_ISLNK(s.st_mode): os.symlink(os.readlink(a),b)
        elif stat.S_ISDIR(s.st_mode):
            os.mkdir(b,0o700)
            for child in os.listdir(a): put(join(a,child),join(b,child))
        elif stat.S_ISREG(s.st_mode):
            with open(a,'rb',opener=lambda p,f:os.open(p,f|os.O_NOFOLLOW|os.O_NONBLOCK)) as r, open(b,'xb') as w:
                if not os.path.samestat(s,os.fstat(r.fileno())): fail(errno.EPERM,a)
                while True:
                    data = r.read(262144)
                    if not data: break
                    w.write(data)
                    progress(len(data))
        else: fail(errno.ENOTSUP,a)
        if not stat.S_ISLNK(s.st_mode):
            os.utime(b,ns=(s.st_atime_ns,s.st_mtime_ns))
            os.chmod(b,s.st_mode & 0o777)
        progress(1)
    stage = join(realpath(dirname(dest)),'.dot-copy-'+os.urandom(12).hex())
    os.mkdir(stage,0o700)
    try:
        part = join(stage,'item')
        put(src,part)
        target = publish(part,join(dirname(stage),basename(dest)),policy)
        return join(dirname(dest),basename(target))
    finally: remove(stage)
def main(op,policy,*args):
    if op in ('makeFolder','makeFile'):
        emit('path',reserve(source(args[0]),op == 'makeFolder',policy))
        return
    if op == 'rename':
        src = source(args[0])
        emit('path',publish(src,join(dirname(src),leaf(args[1])),policy))
        return
    folder,paths = absolute(args[0]),list(map(source,args[1:]))
    if not stat.S_ISDIR(os.stat(folder).st_mode): fail(errno.ENOTDIR,folder)
    sent = 0
    def progress(n):
        nonlocal sent
        old,sent = sent,sent+n
        if old//262144 != sent//262144:
            emit('progress',(i+min(sent/total,0.999))/len(paths))
            sys.stdout.buffer.flush()
    for i,p in enumerate(paths):
        if directory(p) and (realpath(folder)+'/').startswith(realpath(p)+'/'): fail(errno.EINVAL,p)
        dest = join(folder,basename(p))
        if policy == 'error' and exists(dest): fail(errno.EEXIST,dest)
        if op == 'move':
            try:
                target = publish(p,dest,policy)
                emit('path',target)
                emit('progress',(i+1)/len(paths))
                sys.stdout.buffer.flush()
                continue
            except OSError as e:
                if e.errno != errno.EXDEV: raise
        total,sent = weight(p),0
        target = copy(p,dest,policy,progress)
        if op == 'move': remove(p)
        emit('path',target)
        emit('progress',(i+1)/len(paths))
        sys.stdout.buffer.flush()
"""#
    private static let trash = #"""
import time
root = join(share,'Trash')
files,infos = join(root,'files'),join(root,'info')
def prepare(create):
    for path in (join(home,'.local'),share,root,files,infos):
        if create:
            try: os.mkdir(path,0o700)
            except FileExistsError: pass
        if exists(path) and not directory(path): fail(errno.EPERM,path)
def metadata(path):
    from urllib.parse import unquote
    if not exists(path): return '',''
    raw = read(path,65536)
    try:
        lines = raw.decode('utf8').split('\n')
        if lines[0].rstrip('\r') != '[Trash Info]': return '',''
        values = dict(row.rstrip('\r').split('=',1) for row in lines[1:] if '=' in row)
        original = unquote(values['Path'],errors='strict')
        if not original.startswith('/') or '..' in original.split('/') or '\0' in original: return '',''
        date = values['DeletionDate']
        if len(date) != 19 or date[4:5]+date[7:8]+date[10:11]+date[13:14]+date[16:17] != '--T::': return '',''
        parts = tuple(int(date[i:j]) for i,j in ((0,4),(5,7),(8,10),(11,13),(14,16),(17,19)))
        stamp = int(time.mktime(parts+(0,0,-1)))
        if time.strftime('%Y-%m-%dT%H:%M:%S',time.localtime(stamp)) != date: return '',''
        return source(original),stamp
    except (KeyError,ValueError,OverflowError): return '',''
def put(path):
    from urllib.parse import quote
    if (root+'/').startswith(path+'/') or path.startswith(root+'/'): fail(errno.EPERM,path)
    name = basename(path)
    if len(name.encode()) > 235: name = os.urandom(16).hex()
    folder = directory(path)
    for n in range(1,10001):
        target = candidate(join(files,name),n,folder)
        info = join(infos,basename(target)+'.trashinfo')
        if exists(target) or exists(info): continue
        try: record = open(info,'x',encoding='ascii')
        except FileExistsError: continue
        try:
            with record:
                record.write('[Trash Info]\nPath='+quote(path)+'\nDeletionDate='+time.strftime('%Y-%m-%dT%H:%M:%S')+'\n')
            return publish(path,target,'error')
        except BaseException:
            if not exists(target): unlink(info)
            raise
    fail(errno.EEXIST,path)
def main(op,*args):
    if op != 'erase' or any(p.startswith(root+'/') for p in args): prepare(op == 'trash')
    if op == 'trashList' or op == 'empty':
        args = [join(files,n) for n in os.listdir(files)] if exists(files) else []
    if op == 'restore': args,expected = args[:1],args[1]
    for arg in args:
        p = source(arg)
        if op == 'trash':
            emit('path',put(p))
            continue
        if op == 'erase' and dirname(p) != files:
            remove(p)
            continue
        if dirname(p) != files: fail(errno.EPERM,p)
        info = join(infos,basename(p)+'.trashinfo')
        if op == 'trashList':
            try: original,deleted = metadata(info)
            except OSError as e:
                emit('warning',info,str(e))
                original,deleted = '',''
            item(p,original,deleted,info)
        elif op == 'restore':
            dest,_ = metadata(info)
            if not dest or dest != expected or dest.startswith(root+'/'): fail(errno.EINVAL,info)
            emit('path',publish(p,dest,'error'))
            unlink(info)
        else:
            remove(p)
            if exists(info): unlink(info)
    if op == 'empty' and exists(infos):
        for name in os.listdir(infos):
            if name.endswith('.trashinfo') and not exists(join(files,name[:-10])): unlink(join(infos,name))
"""#
}

extension GuestFilesGuest {
    // Both the core image and macOS have Bash. Count glob entries without parsing ls or starting Python.
    static let signature = #"""
exec /bin/bash -c '
set -e
shopt -s nullglob dotglob
stamp() {
    if [[ "$OSTYPE" == linux* ]]; then
        stat -L -c "%y %s" "$1"
    else
        stat -L -f "%m %z" "$1"
    fi
}
folder() {
    if [ ! -e "$1" ]; then printf "missing\n"; return; fi
    [ -d "$1" ] && [ -x "$1" ] && [ -r "$1" ] || { printf "%s\n" "$1" >&2; exit 1; }
    stamp "$1"
    set -- "$1"/*
    printf "%s\n" "$#"
}
IFS= read -r -d "" op
case "$op" in
    folder) IFS= read -r -d "" path; [[ "$path" == /* ]] || exit 1; folder "$path";;
    trash) folder "$HOME/.local/share/Trash/files"; folder "$HOME/.local/share/Trash/info";;
    applications) folder "$HOME/.local/share/applications"; folder /usr/local/share/applications; folder /usr/share/applications;;
    recent) p="$HOME/.local/share/recently-used.xbel"; if [ -e "$p" ]; then stamp "$p"; else printf "missing\n"; fi;;
    mounts) if [ -r /proc/mounts ]; then cksum < /proc/mounts; else stamp /; fi;;
esac'
"""#
}
