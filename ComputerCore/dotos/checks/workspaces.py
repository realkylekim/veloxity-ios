"""Run the real AT-SPI walker and actions offline with a fake bus and X11 client list."""
import json
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

here = Path(__file__).resolve().parents[1] / 'agent'
manifest = here if (here / 'Cargo.toml').exists() else here.parents[2] / 'dotos/agent'
main = r'''
use serde_json::{Value, json};
mod access;
type Answer = Result<Value, String>;
fn text<'a>(v: &'a Value, key: &str) -> Result<&'a str,String> { v[key].as_str().ok_or("missing".into()) }
fn input() -> Value { serde_json::from_str(&std::env::args().nth(1).unwrap()).unwrap() }
mod desk {
    pub fn answer(area: &str, name: &str, _: &super::Value) -> super::Answer {
        assert_eq!((area,name), ("window","list"));
        Ok(super::input()["windows"].clone())
    }
}
fn main() {
    let request = input();
    let result = access::answer(request["method"].as_str().unwrap(), &request["params"]);
    println!("{}",match result { Ok(v) => json!({"Ok":v}), Err(e) => json!({"Err":e}) });
}
'''
bus = r'''
struct Bus;
impl Bus {
    fn open() -> Result<Self,String> { Ok(Self) }
    fn ask(&mut self, m: MarshalledMessage) -> Result<MarshalledMessage,String> {
        let h = &m.dynheader;
        let path = h.object.as_deref().unwrap();
        let target = h.destination.as_deref().unwrap();
        let member = h.member.as_deref().unwrap();
        let mut r = MarshalledMessage::new();
        let b = &mut r.body;
        let place = |p| (":1.2", rustbus::wire::ObjectPath::new(p).unwrap());
        let children: &[&str] = match (target,path) {
            ("org.a11y.atspi.Registry",_) => &[ROOT], (_,ROOT) => &["/one","/two"],
            (_,"/one") => &["/button"], (_,"/two") => &["/field"], _ => &[]
        };
        match member {
            "Get" => {
                let mut args = m.body.parser();
                let _:String = args.get().unwrap();
                match args.get::<String>().unwrap().as_str() {
                    "Name" => b.push_variant("Editor").unwrap(),
                    "ChildCount" => b.push_variant(children.len() as i32).unwrap(),
                    "Parent" => b.push_variant(place(match path {
                        "/button" => "/one", "/field" => "/two", "/one"|"/two" => ROOT,
                        "/loop" => "/loop", _ => return Err("Gone".into())
                    })).unwrap(),
                    _ => panic!()
                }
            }
            "GetChildAtIndex" => b.push_param(place(children[m.body.parser().get::<i32>().unwrap() as usize])).unwrap(),
            "GetState" => b.push_param(vec![1u32<<25]).unwrap(),
            "GetRoleName" => b.push_param(match path { "/one"|"/two" => "frame", ROOT => "application", _ => "button" }).unwrap(),
            "GetConnectionUnixProcessID" => b.push_param(44u32).unwrap(),
            "GetExtents" => b.push_param((if path == "/two" { 500i32 } else { 0 },0i32,500i32,300i32)).unwrap(),
            "SetTextContents"|"DoAction" => { println!("{member} {path}"); b.push_param(true).unwrap() }
            _ => panic!("Unexpected call {member}")
        }
        Ok(r)
    }
'''
class Guest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        folder = Path(tmp.name)
        for name in ('Cargo.toml', 'Cargo.lock'):
            shutil.copy(manifest / name, folder)
        (folder / 'src').mkdir()
        (folder / 'src/main.rs').write_text(main)
        src = (here / 'src/access.rs').read_text()
        src = src[:src.index('struct Bus(')] + bus + src[src.index('    fn call('):]
        (folder / 'src/access.rs').write_text('#![allow(unused)]\n' +
                                             src.replace('desk, fault, Answer','desk, Answer'))
        subprocess.run(['cargo','build','--offline','--locked','--quiet','--target-dir','target'], cwd=folder, check=True)
        cls.guest = folder / 'target/debug/dot-agent'

    def setUp(self):
        self.windows = [dict(id=i, pid=44, title='Editor', x=x, y=0, width=500, height=300) for i,x in [(7,0),(8,500)]]

    def call(self, method, **params):
        request = dict(method=method, params=params, windows=self.windows)
        lines = subprocess.check_output([self.guest,json.dumps(request)], text=True).splitlines()
        return json.loads(lines[-1]), lines[:-1]

    def test_tree(self):
        for method in ('tree','only.tree'):
            result, actions = self.call(method, only=[7])
            self.assertEqual(actions, [])
            self.assertEqual([(p['window'],p['id']) for p in result['Ok']['parts']], [(7,':1.2|/one'),(7,':1.2|/button')])

    def test_actions(self):
        for method, event in [('press','DoAction'),('write','SetTextContents')]:
            for name in (method,'only.' + method):
                r, actions = self.call(name, id=':1.2|/button', text='yes', only=[7])
                self.assertEqual((r,actions), ({'Ok': True},[event + ' /button']))
                for path in ['field','missing','loop']:
                    r, actions = self.call(name, id=':1.2|/' + path, text='no', only=[7])
                    self.assertIn('outside',r['Err'])
                    self.assertEqual(actions, [])

    def test_ambiguous_or_changed(self):
        self.windows.append(dict(self.windows[0],id=9))
        self.assertIn('Err',self.call('press',id=':1.2|/button',only=[7])[0])
        self.windows.pop()
        self.windows[0]['pid'] = 99
        self.assertEqual(self.call('tree',only=[7])[0]['Ok']['parts'],[])
        self.assertIn('Err',self.call('write',id=':1.2|/button',only=[7],text='no')[0])

    def test_bad_scope(self):
        for params in [{}, *[dict(only=v) for v in [None,[],[0],[True],[7,-1],[7.5],['7'],[2**32]]]]:
            result, actions = self.call('only.press',id=':1.2|/button',**params)
            self.assertIn('Err',result)
            self.assertEqual(actions,[])
        self.assertIn('Err',self.call('focus',id=':1.2|/button',only=[7])[0])

    def test_regular(self):
        self.assertEqual(self.call('press',id=':1.2|/field'), ({'Ok':True},['DoAction /field']))

if __name__ == '__main__':
    unittest.main()
