//! One bus connection per open window. The cache supplies the hierarchy in one
//! reply. Only the object named by a signal needs another look.
use crate::parts::{done, say, WindowInfo};
use rustbus::connection::{ll_conn::DuplexConn, Timeout};
use rustbus::message_builder::{MarshalledMessage as Message, MessageBuilder};
use rustbus::wire::{ObjectPath, unmarshal::traits::Variant};
use rustbus::{MessageType, RpcConn, Signature, Unmarshal};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::io::{Read, Write};
use std::sync::mpsc::{channel, Sender};
use std::time::{Duration, Instant};

const LIMIT: Timeout = Timeout::Duration(Duration::from_millis(550));
const REG: &str = "org.a11y.atspi.Registry";
const ROOT: &str = "/org/a11y/atspi/accessible/root";
const PROPS: &str = "org.freedesktop.DBus.Properties";
type Place = (String, ObjectPath<String>);
#[derive(Signature, Unmarshal)]
struct Item {
    object: Place, _app: Place, parent: Place, index: i32, count: i32, faces: Vec<String>,
    name: String, role: u32, description: String, state: Vec<u32>,
}
impl Item {
    fn has(&self, face: &str) -> bool { self.faces.iter().any(|s| s.rsplit('.').next() == Some(face)) }
    fn state(&self, bit: usize) -> bool { self.state.get(bit/32).is_some_and(|n| n & (1 << (bit%32)) != 0) }
    fn kind(&self) -> &'static str {
        match self.role {
            2|16|23|69 => "window", 5|12 => "date", 6|18 => "canvas", 7 => "check", 9 => "color", 11 => "combo",
            15|48|51 => "slider", 19 => "file", 22 => "font", 26|27 => "image", 29|73|81|83|116 => "label",
            31|98 => "list", 8|32|35|45|56|90|91 => "item", 33|41 => "menu", 34 => "menubar", 37|84 => "page",
            38 => "tabs", 40|79 => "entry", 42|103 => "progress", 43|129 => "button", 44 => "radio",
            49|68 => "scroll", 50 => "separator", 52 => "spin", 53 => "split", 54 => "status", 55 => "table",
            60 => "terminal", 61 if self.state(26) => "entry", 61|94 => "text", 62 => "toggle", 63 => "toolbar",
            65|66 => "tree", 88 => "link", 130 => "switch", _ => "box",
        }
    }
}
fn call(to: &str, path: &str, face: &str, method: &str) -> Message {
    MessageBuilder::new().call(method).on(path).at(to).with_interface(face).build()
}
// GTK 4 creates some accessible objects lazily. Ask for all descendants
// before reading the cache so children outside the focus chain are included.
#[derive(Signature, rustbus::Marshal)]
struct Rule {
    states:Vec<i32>, state_match:i32, attributes:std::collections::HashMap<String,String>, attribute_match:i32,
    roles:Vec<i32>, role_match:i32, interfaces:Vec<String>, interface_match:i32, invert:bool,
}
struct Bus(RpcConn);
impl Bus {
    fn at(addr: &str) -> Option<Self> {
        let path = addr.split(',').find_map(|v| v.strip_prefix("unix:path="))?;
        let mut c = DuplexConn::connect_to_bus(nix::sys::socket::UnixAddr::new(path).ok()?, false).ok()?;
        c.send_hello(LIMIT).ok()?; Some(Self(RpcConn::new(c)))
    }
    fn ask(&mut self, mut m: Message) -> Option<Message> {
        let id = self.0.send_message(&mut m).ok()?.write(LIMIT).ok()?;
        let r = self.0.wait_response(id, LIMIT).ok()?;
        (r.typ != MessageType::Error).then_some(r)
    }
    fn cache(&mut self, app:&str) -> Option<Vec<Item>> {
        let r=self.ask(call(app,"/org/a11y/atspi/cache","org.a11y.atspi.Cache","GetItems"))?;
        r.body.parser().get().ok()
    }
    fn realize(&mut self,app:&str,root:&str,list:&[Item]) {
        let mut m=call(app,root,"org.a11y.atspi.Collection","GetMatches");
        let rule=Rule { states:vec![0;2], state_match:1, attributes:Default::default(), attribute_match:1, roles:vec![0;4], role_match:1, interfaces:vec![], interface_match:1, invert:false };
        if m.body.push_param4(rule,1u32,4096i32,true).is_ok() && self.ask(m).is_some() { return }
        // Some bridges lack Collection. Pipeline queries for missing children
        // by depth, limiting both the number of requests and the elapsed time.
        let mut waiting=vec![root.to_owned()]; let mut seen=std::collections::BTreeSet::new();
        let deadline=Instant::now()+Duration::from_millis(750);
        while !waiting.is_empty() && Instant::now()<deadline && seen.len()<256 {
            let mut ids=vec![];
            for path in std::mem::take(&mut waiting).into_iter().take(64) {
                if !seen.insert(path.clone()) { continue }
                if let Some(i)=list.iter().find(|i| i.object.1.as_ref()==path) {
                    let known:Vec<_>=list.iter().filter(|j| j.parent.1.as_ref()==path).map(|j|j.object.1.as_ref().to_owned()).collect();
                    if i.count>=0 && i.count as usize==known.len() { waiting.extend(known); continue }
                }
                let mut m=call(app,&path,"org.a11y.atspi.Accessible","GetChildren");
                if let Ok(send)=self.0.send_message(&mut m) {
                    if let Ok(id)=send.write(LIMIT) { ids.push(id) }
                };
            }
            for id in ids {
                if Instant::now()>=deadline { return }
                let Ok(r)=self.0.wait_response(id,LIMIT) else { return };
                if let Ok(children)=r.body.parser().get::<Vec<Place>>() {
                    waiting.extend(children.into_iter().filter(|(name,_)|name==app).map(|(_,p)|p.as_ref().to_owned()));
                }
            }
        }
    }
    fn open(pid: u32) -> Option<(Self, String)> {
        let mut session = Self::at(&std::env::var("DBUS_SESSION_BUS_ADDRESS").ok()?)?;
        let address: String = session.ask(call("org.a11y.Bus","/org/a11y/bus","org.a11y.Bus","GetAddress"))?.body.parser().get().ok()?;
        let mut bus = Self::at(&address)?;
        let apps: Vec<Place> = bus.ask(call(REG,ROOT,"org.a11y.atspi.Accessible","GetChildren"))?.body.parser().get().ok()?;
        for (name, _) in apps {
            let mut m = call("org.freedesktop.DBus","/org/freedesktop/DBus","org.freedesktop.DBus","GetConnectionUnixProcessID");
            m.body.push_param(&name).ok()?;
            if bus.ask(m).and_then(|r| r.body.parser().get::<u32>().ok()) == Some(pid) { return Some((bus,name)) }
        }
        None
    }
}
struct Tree {
    bus: Bus, app: String, win: u32, root: String, seq: u32, items: BTreeMap<String,Item>,
    sent: BTreeMap<String,Value>, texts: BTreeMap<String,(u32,String)>, ranges: BTreeMap<String,(usize,usize)>,
}
impl Tree {
    fn open(w: &WindowInfo) -> Option<Self> {
        let (mut bus,app) = Bus::open(w.pid)?;
        for face in ["Event.Object","Cache"] {
            bus.ask(rustbus::standard_messages::add_match(&format!("type='signal',sender='{app}',interface='org.a11y.atspi.{face}'")))?;
        }
        let mut m = call(REG,"/org/a11y/atspi/registry",REG,"RegisterEvent");
        m.body.push_param3("Object",Vec::<String>::new(),&app).ok()?;
        if bus.ask(m).is_none() {
            let mut m = call(REG,"/org/a11y/atspi/registry",REG,"RegisterEvent");
            m.body.push_param("Object").ok()?; bus.ask(m)?;
        }
        let mut list=bus.cache(&app)?;
        let frames: Vec<_> = list.iter().filter(|i| i.kind() == "window").collect();
        let frame = frames.iter().find(|i| i.name == w.title).copied().or_else(|| (frames.len()==1).then(|| frames[0]))?;
        let root = frame.object.1.as_ref().to_owned();
        if list.len()<32 || list.iter().any(|i| i.count<0) {
            bus.realize(&app,&root,&list);
            if let Some(all)=bus.cache(&app) { list=all }
        }
        let mut items: BTreeMap<String,_> = list.into_iter().map(|i| (i.object.1.as_ref().to_owned(),i)).collect();
        let parents: BTreeMap<_,_> = items.iter().map(|(p,i)| (p.clone(),i.parent.1.as_ref().to_owned())).collect();
        items.retain(|p,_| {
            let mut here = p;
            for _ in 0..64 { if here == &root { return true } let Some(parent) = parents.get(here) else { break }; here = parent }
            false
        });
        if !items.values().any(|i| !matches!(i.kind(),"window"|"box"|"canvas"|"scroll")) { return None }
        Some(Self { bus,app,root,win:w.win,seq:0,items,sent:BTreeMap::new(),texts:BTreeMap::new(),ranges:BTreeMap::new() })
    }
    fn id(&self, path: &str) -> String { format!("a{}.{path}",self.win) }
    fn message(&self, path: &str, face: &str, method: &str) -> Message { call(&self.app,path,&format!("org.a11y.atspi.{face}"),method) }
    fn get(&mut self, path: &str, face: &str, name: &str) -> Option<Message> {
        let mut m=call(&self.app,path,PROPS,"Get"); m.body.push_param2(format!("org.a11y.atspi.{face}"),name).ok()?; self.bus.ask(m)
    }
    fn node(&mut self, path: &str, extra: bool) -> Option<Value> {
        let i=self.items.get(path)?; let k=i.kind();
        let mut v=json!({"id":self.id(path),"kind":k,"at":i.index.max(0)});
        if matches!(k,"combo"|"tabs") {
            let mut children:Vec<_>=self.items.values().filter(|j|j.parent.1.as_ref()==path).collect();
            children.sort_by_key(|j|j.index);
            if !children.is_empty() {
                v["opts"]=json!(children.iter().map(|j|&j.name).collect::<Vec<_>>());
                if let Some(row)=children.iter().find(|j|j.state(23)) { v["n"]=json!(row.index) }
            }
        }
        if path!=self.root { v["in"]=json!(self.id(i.parent.1.as_ref())) }
        if !i.name.is_empty() && i.role!=40 { v[if k=="label" {"text"} else {"name"}]=json!(i.name) }
        if !i.description.is_empty() { v["tip"]=json!(i.description) }
        if !i.state(8) && !i.state(24) { v["off"]=json!(true) }
        if !i.state(25) { v["hidden"]=json!(true) }
        if i.state(12) { v["focus"]=json!(true) }
        if i.role==40 { v["secret"]=json!(true) }
        if matches!(k,"check"|"radio"|"switch"|"toggle") { v["v"]=json!(i.state(4) || i.state(20)) }
        if matches!(k,"entry"|"text") && !i.has("EditableText") { v["edit"]=json!(false) }
        if matches!(k,"list"|"tree"|"table") { v["total"]=json!(i.count.max(0)); if i.state(18) { v["many"]=json!(true) } }
        let (value,image,table)=(i.has("Value"),i.has("Image"),i.has("Table"));
        if extra && value {
            for (name,key) in [("CurrentValue","v"),("MinimumValue","least"),("MaximumValue","most"),("MinimumIncrement","step")] {
                if let Some(n)=self.get(path,"Value",name).and_then(|m| m.body.parser().get::<Variant>().ok()?.get::<Double>().ok()) { v[key]=json!(n.0) }
            }
        }
        if extra && image && v["name"].is_null() {
            if let Some(s)=self.get(path,"Image","ImageDescription").and_then(|m| m.body.parser().get::<Variant>().ok()?.get::<String>().ok()) { v["name"]=json!(s) }
        }
        if extra && table {
            if let Some(n)=self.get(path,"Table","NRows").and_then(|m| m.body.parser().get::<Variant>().ok()?.get::<i32>().ok()) { v["total"]=json!(n) }
            if let Some(n)=self.get(path,"Table","NColumns").and_then(|m| m.body.parser().get::<Variant>().ok()?.get::<i32>().ok()) {
                let mut headers:Vec<_>=self.items.values().filter(|i| i.parent.1.as_ref()==path && matches!(i.role,10|57)).collect();
                headers.sort_by_key(|i|i.index);
                v["cols"]=json!((0..n.clamp(0,256) as usize).map(|j| json!({"name":headers.get(j).map_or("",|h|h.name.as_str()),"kind":"text"})).collect::<Vec<_>>());
            }
        }
        Some(v)
    }
    fn text(&mut self,path:&str,full:bool) -> Option<()> {
        let i=self.items.get(path)?;
        if i.role==40 || !i.has("Text") || !matches!(i.kind(),"entry"|"text") { return None }
        let mut m=self.message(path,"Text","GetText"); m.body.push_param2(0i32,-1i32).ok()?;
        let now:String=self.bus.ask(m)?.body.parser().get().ok()?;
        let id=self.id(path); let (rev,old)=self.texts.entry(path.into()).or_default();
        if full || *old!=now || *rev==0 {
            let n=now.chars().count();
            let (from,to,end)=if full || n>400000 || old.chars().count()>400000 {
                (0,if full {0} else {old.chars().count().min(400000)},n.min(400000))
            } else {
                let from=old.chars().zip(now.chars()).take_while(|(a,b)|a==b).count();
                let size=old.chars().count();
                let tail=old.chars().rev().zip(now.chars().rev()).take(size.min(n)-from).take_while(|(a,b)|a==b).count();
                (from,size-tail,n-tail)
            };
            *rev+=1; *old=now;
            let mut t=json!({"t":"text","id":id,"rev":rev,"from":from,"to":to,"size":n,"put":old.chars().skip(from).take(end-from).collect::<String>()});
            if n>400000 { t["more"]=json!(true) } say(t)
        }
        Some(())
    }
    fn put(&mut self, paths:Vec<String>, cut:Vec<String>, full:bool) {
        let mut nodes=vec![]; let deadline=Instant::now()+Duration::from_secs(2);
        for p in &paths {
            if let Some(v)=self.node(p,Instant::now()<deadline) {
                if full || self.sent.get(p)!=Some(&v) { self.sent.insert(p.clone(),v.clone()); nodes.push(v); }
            }
        }
        if full || !nodes.is_empty() || !cut.is_empty() {
            self.seq+=1; let mut v=json!({"t":"put","win":self.win,"seq":self.seq,"nodes":nodes,"cut":cut});
            if full { v["full"]=json!(true) } say(v)
        }
        for p in paths { if Instant::now()<deadline { self.text(&p,full); } }
    }
    fn rows(&self,path:&str) {
        let Some(&(from,count))=self.ranges.get(path) else { return };
        let mut rows:Vec<_>=self.items.values().filter(|i| i.parent.1.as_ref()==path && !matches!(i.role,10|57)).collect();
        rows.sort_by_key(|i| i.index);
        let cols=self.sent.get(path).and_then(|v|v["cols"].as_array()).map_or(1,|v|v.len().max(1));
        let step=if rows.first().is_some_and(|i|i.role==56) {cols} else {1};
        let data:Vec<_>=rows.chunks(step).enumerate().skip(from).take(count).map(|(index,row)| {
            let mut cells:Vec<_>=row.iter().map(|i|i.name.as_str()).collect();
            if row[0].role==90 {
                let mut children:Vec<_>=self.items.values().filter(|i|i.parent.1.as_ref()==row[0].object.1.as_ref()).collect();
                children.sort_by_key(|i|i.index);
                if !children.is_empty() { cells=children.iter().map(|i|i.name.as_str()).collect() }
            }
            json!({"k":index.to_string(),"c":cells,"on":row.iter().any(|i|i.state(23))})
        }).collect();
        say(json!({"t":"rows","id":self.id(path),"from":from,"total":rows.len().div_ceil(step),"rows":data}));
    }
    fn event(&mut self,m:Message) -> Option<()> {
        let mut path=m.dynheader.object?; let mut parser=m.body.parser();
        match m.dynheader.member.as_deref()? {
            "AddAccessible" => {
                let item:Item=parser.get().ok()?;
                if !self.items.contains_key(item.parent.1.as_ref()) { return None }
                path=item.object.1.as_ref().into(); self.items.insert(path.clone(),item);
            }
            "RemoveAccessible" => {
                let place:Place=parser.get().ok()?; path=place.1.as_ref().into();
                let i=self.items.remove(&path)?; self.sent.remove(&path); self.texts.remove(&path); self.ranges.remove(&path);
                self.put(vec![],vec![self.id(&path)],false); self.rows(i.parent.1.as_ref()); return Some(())
            }
            "StateChanged" => {
                let key:String=parser.get().ok()?; let on:i32=parser.get().ok()?;
                let bit=match key.as_str() { "checked"=>4,"enabled"=>8,"focused"=>12,"pressed"=>20,"selected"=>23,"showing"=>25,_=>return None };
                let word=self.items.get_mut(&path)?.state.first_mut()?;
                if on!=0 { *word|=1<<bit } else { *word&=!(1<<bit) }
            }
            "PropertyChange" => {
                let key:String=parser.get().ok()?;
                if key=="accessible-name" {
                    let name=self.get(&path,"Accessible","Name")?.body.parser().get::<Variant>().ok()?.get::<String>().ok()?;
                    self.items.get_mut(&path)?.name=name;
                }
            }
            "TextCaretMoved" => {
                let _:String=parser.get().ok()?; let n:i32=parser.get().ok()?;
                if self.items.contains_key(&path) { say(json!({"t":"mark","id":self.id(&path),"from":n,"to":n})) }
                return Some(())
            }
            "TextSelectionChanged" => {
                if !self.texts.contains_key(&path) { return None }
                let mut m=self.message(&path,"Text","GetSelection"); m.body.push_param(0i32).ok()?;
                let reply=self.bus.ask(m)?; let mut p=reply.body.parser();
                let a:i32=p.get().ok()?; let b:i32=p.get().ok()?;
                if a>=0 && b>=0 { say(json!({"t":"mark","id":self.id(&path),"from":a,"to":b})) }
                return Some(())
            }
            "TextChanged"|"SelectionChanged"|"ChildrenChanged" => {},
            _=>return None
        }
        let parent=self.items.get(&path)?.parent.1.as_ref().to_owned();
        let mut changed=vec![path.clone()];
        if self.items.get(&parent).is_some_and(|i|matches!(i.kind(),"combo"|"tabs")) { changed.push(parent.clone()) }
        self.put(changed,vec![],false); self.rows(&parent); self.rows(&path); Some(())
    }
    fn act(&mut self,v:&Value) -> Option<()> {
        let path=v["id"].as_str()?.split_once('.')?.1;
        self.items.get(path)?;
        let m=match v["do"].as_str()? {
            "rows"=>{ self.ranges.insert(path.into(),(v["from"].as_u64()? as usize,v["count"].as_u64()?.min(1024) as usize)); self.rows(path); return Some(()) }
            "focus"=>self.message(path,"Component","GrabFocus"),
            "press"=>{ let mut m=self.message(path,"Action","DoAction"); m.body.push_param(0i32).ok()?; m }
            "row"|"pick"=>{
                let index=v["key"].as_str().and_then(|s|s.parse::<i32>().ok()).or_else(||v["n"].as_i64().map(|n| n as i32))?;
                match v["act"].as_str() {
                    Some("open"|"check")=>{
                        let child=self.items.values().find(|i|i.parent.1.as_ref()==path && i.index==index)?;
                        let mut m=self.message(child.object.1.as_ref(),"Action","DoAction"); m.body.push_param(0i32).ok()?; m
                    }
                    Some("select"|"add")|None=>{
                        if v["act"]=="select" { self.bus.ask(self.message(path,"Selection","ClearSelection")); }
                        let mut m=self.message(path,"Selection","SelectChild"); m.body.push_param(index).ok()?; m
                    }
                    _=>return None
                }
            }
            "mark"=>{
                let (a,b)=(v["from"].as_i64()? as i32,v["to"].as_i64()? as i32);
                if a==b { let mut m=self.message(path,"Text","SetCaretOffset"); m.body.push_param(a).ok()?; m }
                else {
                    let existing=self.bus.ask(self.message(path,"Text","GetNSelections"))?.body.parser().get::<i32>().ok()?;
                    let mut m=self.message(path,"Text",if existing>0 {"SetSelection"} else {"AddSelection"});
                    if existing>0 { m.body.push_param(0i32).ok()? }
                    m.body.push_param2(a,b).ok()?; m
                }
            }
            "value" if v["v"].is_boolean()=>{
                if self.items.get(path)?.state(4)==v["v"].as_bool()? { return Some(()) }
                let mut m=self.message(path,"Action","DoAction"); m.body.push_param(0i32).ok()?; m
            }
            "value" if v["v"].is_number()=>{
                let mut m=call(&self.app,path,PROPS,"Set"); m.body.push_param2("org.a11y.atspi.Value","CurrentValue").ok()?; m.body.push_variant(Double(v["v"].as_f64()?)).ok()?; m
            }
            "value"|"text"=>{
                let next=if v["do"]=="text" {
                    self.text(path,false)?;
                    let (rev,old)=self.texts.get(path)?;
                    if *rev as u64!=v["rev"].as_u64()? { self.text(path,true); return None }
                    let (a,b)=(v["from"].as_u64()? as usize,v["to"].as_u64()? as usize);
                    if a>b || b>old.chars().count() { return None }
                    old.chars().take(a).chain(v["put"].as_str()?.chars()).chain(old.chars().skip(b)).collect::<String>()
                } else { v["v"].as_str()?.to_owned() };
                let mut m=self.message(path,"EditableText","SetTextContents"); m.body.push_param(next).ok()?; m
            }
            _=>return None
        };
        let r=self.bus.ask(m)?;
        if r.body.parser().get::<bool>().ok()==Some(false) { return None }
        Some(())
    }
}

pub struct Access { queue:Sender<Value>, wake:UnixStream }
impl Access {
    pub fn send(&self,v:Value) -> Result<(),()> {
        self.queue.send(v).map_err(|_|())?;
        let _=(&self.wake).write(&[1]); Ok(())
    }
}
pub fn start(w:WindowInfo) -> Option<Access> {
    let (tx,rx)=channel::<Value>();
    let (wake,mut input)=UnixStream::pair().ok()?;
    let _=wake.set_nonblocking(true);
    std::thread::spawn(move || {
        // Registry membership is enough for discovery. Do not read a tree
        // or subscribe to object events until the app requests this window.
        // GTK may register just after the window manager receives MapNotify.
        let mut available=Bus::open(w.pid).is_some();
        if !available {
            std::thread::sleep(Duration::from_millis(750));
            available=Bus::open(w.pid).is_some();
        }
        w.announce(if available { "atspi" } else { "none" });
        let mut tree:Option<Tree>=None;
        loop {
            let v=if let Some(t)=tree.as_mut() {
                while let Some(m)=t.bus.0.try_get_signal() { t.event(m); }
                match rx.try_recv() {
                    Ok(v)=>v,
                    Err(std::sync::mpsc::TryRecvError::Disconnected)=>break,
                    Err(_)=>{
                        let mut fds=[t.bus.0.conn().as_raw_fd(),input.as_raw_fd()].map(|fd|libc::pollfd{fd,events:libc::POLLIN,revents:0});
                        if unsafe { libc::poll(fds.as_mut_ptr(),2,-1) }>0 {
                            if fds[1].revents!=0 && input.read(&mut [0;256]).unwrap_or(0)==0 { break }
                            if fds[0].revents!=0 && t.bus.0.refill_once(LIMIT).is_err() { tree=None; w.announce("none"); }
                        }
                        continue
                    }
                }
            } else if let Ok(v)=rx.recv() { v } else { break };
            let ok=match v["do"].as_str() {
                Some("open")=>{
                    tree=Tree::open(&w);
                    if let Some(t)=tree.as_mut() { w.announce("atspi"); t.put(t.items.keys().cloned().collect(),vec![],true); true }
                    else { w.announce("none"); false }
                }
                Some("leave")=>{ tree=None; true }
                _=>tree.as_mut().and_then(|t| t.act(&v)).is_some()
            };
            done(&v,(!ok).then_some("The program could not perform that action."));
        }
    });
    Some(Access { queue:tx,wake })
}

// rustbus 0.19 exposes the signature but no floating point trait implementation.
struct Double(f64);
impl Signature for Double {
    fn signature() -> rustbus::signature::Type { rustbus::signature::Type::Base(rustbus::signature::Base::Double) }
    fn alignment() -> usize { 8 }
}
impl rustbus::Marshal for Double {
    fn marshal(&self, ctx:&mut rustbus::wire::marshal::MarshalContext) -> Result<(),rustbus::wire::errors::MarshalError> { self.0.to_bits().marshal(ctx) }
}
impl<'a,'b> Unmarshal<'a,'b> for Double {
    fn unmarshal(ctx:&mut rustbus::wire::unmarshal::UnmarshalContext<'b,'a>) -> Result<(usize,Self),rustbus::wire::errors::UnmarshalError> {
        let (n,bits)=u64::unmarshal(ctx)?; Ok((n,Self(f64::from_bits(bits))))
    }
}
