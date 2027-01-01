/// Install watch in the page world at document start in all frames. The host must also
/// check the sending frame's origin before passing a message to PageRecord.
enum PageScript {
    static let watch = #"""
    (() => {
      "use strict";
      try {
        if (window !== top && (top.location.origin !== location.origin || !top.document)) return;
        const handler = window.webkit?.messageHandlers?.dotPreview;
        if (!handler) return;
        const post = handler.postMessage.bind(handler), later = setTimeout.bind(window);
        const apply = Reflect.apply, construct = Reflect.construct, stringify = JSON.stringify;
        const then = Promise.prototype.then, now = performance.now.bind(performance), epoch = Date.now;
        const listen = EventTarget.prototype.addEventListener, remove = EventTarget.prototype.removeEventListener;
        const encoder = new TextEncoder(), descriptor = Object.getOwnPropertyDescriptor;
        const secret = /^(?:cookie2?|set-cookie2?|(?:proxy-)?authorization)$/i;
        const safe = fn => { try { return fn(); } catch {} };
        const on = (el, name, fn, options) => apply(listen, el, [name, e => safe(() => fn(e)), options]);
        const observe = (promise, success, fail) => apply(then, promise, [
          value => { safe(() => success(value)); }, reason => { safe(() => fail?.(reason)); }
        ]);
        const prefix = Math.random().toString(36).slice(2) + "-";
        let serial = 0, queue = [], scheduled = false;
        const id = () => prefix + (++serial);
        const flush = () => {
          scheduled = false;
          const batch = queue; queue = [];
          if (batch.length) safe(() => post(batch));
        };
        const emit = item => {
          if (queue.length >= 40) return;
          queue.push(item);
          if (!scheduled) { scheduled = true; later(flush, 100); }
        };
        const cut = (value, limit = 4096) => {
          const text = String(value ?? "").slice(0, limit);
          if (text.length * 3 <= limit) return text;
          const bytes = new Uint8Array(limit);
          return text.slice(0, encoder.encodeInto(text, bytes).read);
        };
        const describe = v => {
          if (v instanceof Error) return cut(v.message || v);
          if (typeof v !== "object" || !v) return cut(String(v));
          if (v instanceof Element) return "<" + v.localName + ">";
          let left = 60;
          return cut(safe(() => stringify(v, (key, value) => {
            if (--left < 0) throw 0;
            if (secret.test(key)) return undefined;
            if (typeof value === "string") return value.slice(0, 1024);
            return value;
          })) ?? safe(() => String(v)) ?? "[object]");
        };

        // Proxies preserve the original call receiver, constructor, prototype and constants.
        const originals = new WeakMap(), nativeString = Function.prototype.toString;
        const wrap = (object, key, traps) => safe(() => {
          const original = object[key];
          if (typeof original !== "function") return;
          const replacement = new Proxy(original, traps);
          originals.set(replacement, original);
          object[key] = replacement;
          if (traps.construct && original.prototype.constructor === original) original.prototype.constructor = replacement;
        });
        wrap(Function.prototype, "toString", { apply(fn, self, args) {
          return apply(nativeString, originals.get(self) || self, args);
        }});
        for (const key of ["log","debug","info","warn","error","trace","assert","dir","dirxml","table","group",
                           "groupCollapsed","timeLog","timeEnd","count"]) {
          wrap(console, key, { apply(fn, self, args) {
            const result = apply(fn, self, args);
            safe(() => {
              if (key === "assert" && args[0] || queue.length >= 40) return;
              const level = ({dirxml:"dir",groupCollapsed:"group",timeEnd:"time",timeLog:"time"})[key] || key;
              const stack = new Error().stack || "";
              const at = stack.split("\n").find(s => /@(?:https?|file):/.test(s))?.match(/@(.+):(\d+):\d+$/);
              const text = args.slice(key === "assert" ? 1 : 0, 20).map(describe).join(" ");
              emit({type:"console", level, text:cut(text), time:epoch(), source:cut(at?.[1],2048), line:Number(at?.[2]) || 0});
            });
            return result;
          }});
        }
        on(window, "error", e => {
          const source = e.filename || e.target?.currentSrc || e.target?.src || e.target?.href || "";
          emit({type:"error", message:cut(e.message || "Resource failed to load"), source:cut(source,2048),
                line:e.lineno || 0, stack:cut(e.error?.stack,8192)});
        }, true);
        on(window, "unhandledrejection", e => emit({type:"error", message:describe(e.reason) || "Unhandled rejection",
          stack:cut(e.reason?.stack,8192), source:cut(location.href,2048)}));

        function put(headers, name, value) {
          name = String(name).toLowerCase();
          if (!secret.test(name) && name.length <= 96 && Object.keys(headers).length < 24)
            headers[name] = cut(value, 240);
        }
        function headersOf(input) {
          const headers = Object.create(null);
          safe(() => {
            if (input instanceof Headers) input.forEach((value, name) => put(headers, name, value));
            else if (Array.isArray(input)) { for (const [name, value] of input.slice(0,32)) put(headers,name,value); }
            else if (input) {
              for (const name of Object.keys(input).slice(0,32)) {
                const value = descriptor(input,name)?.value;
                if (typeof value === "string") put(headers,name,value);
              }
            }
          });
          return headers;
        }
        const size = data => typeof data === "string" ? encoder.encode(data).length :
          data instanceof Blob ? data.size : data instanceof ArrayBuffer || ArrayBuffer.isView(data) ? data.byteLength : 0;
        function begin(kind, method, url, data) {
          return {type:"request", id:id(), kind, method:cut(method,32), url:cut(safe(() => new URL(url,document.baseURI).href) || url),
                  sent:size(data), status:0, start:now(), received:0};
        }
        function finish(r, failed) {
          r.duration = Math.max(0, now()-r.start);
          if (failed) r.failed = cut(failed,1024);
          emit(r);
        }
        const textual = type => /^(?:text\/(?!event-stream)|application\/(?:[\w.+-]+\+)?(?:json|xml|javascript)\b)/i.test(type || "");
        wrap(window, "fetch", { apply(fn, self, args) {
          const promise = apply(fn,self,args);
          safe(() => {
            const [input, init] = args, req = input instanceof Request ? input : null;
            // Avoid invoking the page's request option getters a second time.
            const option = key => init && descriptor(init,key)?.value;
            const r = begin("fetch", option("method") || req?.method || "GET", req?.url || input, option("body"));
            r.requestHeaders = headersOf(option("headers") || req?.headers);
            observe(promise, response => {
              r.status = response.status; r.headers = headersOf(response.headers);
              const length = Number(r.headers["content-length"]);
              if (Number.isSafeInteger(length) && length > 0) r.received = length;
              // An unknown length may be a stream that never closes. Never tee it.
              if (r.received > 0 && length <= 4096 && textual(r.headers["content-type"]) &&
                  !r.headers["content-encoding"] && !r.headers["transfer-encoding"] && !response.bodyUsed) {
                const copy = safe(() => response.clone().text());
                if (copy) {
                  observe(copy, text => { r.body = cut(text); finish(r); }, () => finish(r));
                  return;
                }
              }
              finish(r);
            }, error => finish(r, describe(error) || "Fetch failed"));
          });
          return promise;
        }});

        const xhr = XMLHttpRequest.prototype, opened = new WeakMap();
        wrap(xhr, "open", { apply(fn,self,args) {
          const result = apply(fn,self,args);
          safe(() => opened.set(self,{method:args[0],url:args[1],headers:Object.create(null)}));
          return result;
        }});
        wrap(xhr, "setRequestHeader", { apply(fn,self,args) {
          const result = apply(fn,self,args);
          safe(() => put(opened.get(self).headers,args[0],args[1]));
          return result;
        }});
        wrap(xhr, "send", { apply(fn,self,args) {
          safe(() => {
            const entry = opened.get(self), r = begin("xhr",entry.method,entry.url,args[0]);
            r.requestHeaders = entry.headers;
            const done = e => {
              safe(() => {
                for (const name of ["load","error","timeout","abort"]) apply(remove,self,[name,done]);
                r.status = self.status; r.received = e.loaded || 0;
                r.headers = Object.create(null);
                for (const line of self.getAllResponseHeaders().split(/\r?\n/)) {
                  const colon = line.indexOf(":");
                  if (colon > 0) put(r.headers,line.slice(0,colon),line.slice(colon+1).trim());
                }
                if (e.type === "load" && textual(r.headers["content-type"]) && ["","text"].includes(self.responseType))
                  r.body = cut(self.responseText);
                finish(r,e.type === "load" ? "" : e.type);
              });
            };
            for (const name of ["load","error","timeout","abort"]) apply(listen,self,[name,done]);
          });
          return apply(fn,self,args);
        }});
        wrap(Navigator.prototype, "sendBeacon", { apply(fn,self,args) {
          const result = apply(fn,self,args);
          safe(() => finish(begin("beacon","POST",...args),result ? "" : "Beacon rejected"));
          return result;
        }});

        const connections = new WeakMap();
        for (const name of ["WebSocket","EventSource"]) {
          if (!window[name]) continue;
          wrap(window[name].prototype,name === "WebSocket" ? "send" : "close", { apply(fn,self,args) {
            const result = apply(fn,self,args);
            safe(() => connections.get(self)?.(name === "WebSocket" ? "sent" : "closed"));
            return result;
          }});
          wrap(window,name,{ construct(fn,args,target) {
            const socket = construct(fn,args,target);
            safe(() => {
              const row = {type:"connection",id:id(),kind:name.toLowerCase(),url:cut(socket.url),sent:0,received:0,state:"connecting"};
              const update = action => {
                if (action === "sent" || action === "received") row[action]++;
                else row.state = action;
                if (!queue.includes(row)) emit(row);
              };
              connections.set(socket,update);
              for (const event of ["open","close","error","message"])
                on(socket,event,() => update(event === "message" ? "received" : event === "close" ? "closed" : event));
              update("connecting");
            });
            return socket;
          }});
        }
        const load = {type:"load",resources:0,transferred:0};
        const report = () => {
          if (window !== top) return;
          const nav = performance.getEntriesByType("navigation")[0];
          if (nav) {
            if (nav.responseStart) load.ttfb = nav.responseStart;
            if (nav.domContentLoadedEventEnd) load.domReady = nav.domContentLoadedEventEnd;
            if (nav.loadEventEnd) load.load = nav.loadEventEnd;
          }
          if (!queue.includes(load)) emit(load);
        };
        // What is drawn anew because the person touched the page or gave it another size is no longer part of its loading.
        let touched = false;
        for (const type of ["resize","pointerdown","keydown"]) addEventListener(type,() => { if (document.readyState === "complete") touched = true; },{capture:true,passive:true});
        for (const type of ["resource","paint","largest-contentful-paint","layout-shift","navigation"]) safe(() => {
          new PerformanceObserver(list => safe(() => {
            for (const e of list.getEntries()) {
              if (type === "resource") {
                load.resources++; load.transferred += e.transferSize || 0;
                if (!["fetch","xmlhttprequest","beacon","eventsource"].includes(e.initiatorType))
                  emit({type:"request",id:id(),kind:"resource",method:"GET",url:cut(e.name),status:e.responseStatus || 0,
                        start:e.startTime,duration:e.duration,received:e.encodedBodySize || 0});
              } else if (e.name === "first-paint") load.firstPaint = e.startTime;
              else if (e.name === "first-contentful-paint") load.firstContentfulPaint = e.startTime;
              else if (type === "largest-contentful-paint") { if (!touched) load.largestContentfulPaint = e.startTime; }
              else if (type === "layout-shift" && !e.hadRecentInput) load.layoutShift = (load.layoutShift || 0) + e.value;
            }
            report();
          })).observe({type,buffered:true});
        });
        on(window,"load",() => later(() => safe(report),0));
      } catch {}
    })();
    """#

    /// The remaining scripts share one isolated WKContentWorld. Each body can also install
    /// the helpers itself after navigation, before the first call in the new document.
    static let look = #"""
    (() => {
      if (window.dotPreview) return;
      const ids = new WeakMap(), refs = new Map();
      const collected = new FinalizationRegistry(n => refs.delete(n));
      let next = 0, overlay, stop;
      function number(el) {
        if (!ids.has(el)) {
          ids.set(el,++next); refs.set(next,new WeakRef(el)); collected.register(el,next);
        }
        return ids.get(el);
      }
      const view = el => el.ownerDocument.defaultView;
      const style = el => view(el).getComputedStyle(el);
      const parent = el => el.assignedSlot || el.parentElement || el.getRootNode().host || view(el)?.frameElement;
      function find(ref) {
        const el = refs.get(Number(ref))?.deref();
        if (!el?.isConnected) return null;
        let w = view(el);
        while (w && w !== window) {
          if (!w.frameElement?.isConnected) return null;
          w = w.parent;
        }
        return w ? el : null;
      }
      const clean = (s, max = 240) => String(s || "").replace(/\s+/g," ").trim().slice(0,max);
      function rect(el) {
        const r = el.getBoundingClientRect();
        let x = r.x, y = r.y, w = view(el);
        while (w && w !== window && w.frameElement) {
          const f = w.frameElement, b = f.getBoundingClientRect();
          x += b.x + f.clientLeft; y += b.y + f.clientTop; w = w.parent;
        }
        return {x,y,width:r.width,height:r.height};
      }
      function visible(el) {
        const r = el.getBoundingClientRect();
        if (!r.width || !r.height || el === overlay) return false;
        if (el.checkVisibility && !el.checkVisibility({checkOpacity:true,checkVisibilityCSS:true})) return false;
        return style(el).visibility === "visible";
      }
      function walk(visit,images = false) {
        const todo = [document.documentElement];
        let left = 12000;
        while (todo.length && left--) {
          const el = todo.pop();
          if (!el || el === overlay || el.matches("script,style,template,noscript,head")) continue;
          if ((visible(el) || images && el.localName === "img") && visit(el) === false) return;
          let children = (el.shadowRoot || el).children;
          if (el.localName === "slot" && el.assignedElements().length) children = el.assignedElements();
          if (el.localName === "iframe") {
            const child = el.contentDocument?.documentElement;
            if (child && visible(el)) todo.push(child);
            continue;
          }
          for (let i = Math.min(children.length,left)-1; i >= 0; i--) todo.push(children[i]);
        }
      }
      const roles = {button:"button",textarea:"textbox",select:"combobox",summary:"button",img:"img",
                     p:"paragraph",li:"listitem",pre:"code",label:"label",table:"table",iframe:"frame"};
      function role(el) {
        const explicit = el.getAttribute("role");
        if (explicit) return clean(explicit,64);
        if (el.matches("h1,h2,h3,h4,h5,h6")) return "heading";
        if (el.matches("a[href],area[href]")) return "link";
        if (el.localName === "input") return ({submit:"button",reset:"button",button:"button",image:"button",
          checkbox:"checkbox",radio:"radio",range:"slider",number:"spinbutton",search:"searchbox"})[el.type] || "textbox";
        if (el.matches("[contenteditable]:not([contenteditable=false])")) return "textbox";
        if (el.matches("[onclick],[tabindex]") && el.tabIndex >= 0) return "button";
        return roles[el.localName] || "text";
      }
      const interactive = el => /^(button|link|textbox|searchbox|combobox|checkbox|radio|switch|slider|spinbutton|tab|menuitem|option|treeitem)$/.test(role(el));
      const disabled = el => el.matches(":disabled") || !!el.closest("[inert],[aria-disabled=true]");
      const privateField = el => el.type === "password" || el.type === "file" || el.autocomplete?.includes("password");
      function name(el) {
        const by = el.getAttribute("aria-labelledby")?.split(/\s+/).slice(0,16)
          .map(id => el.getRootNode().getElementById?.(id)?.textContent).join(" ");
        return clean(by) || clean(el.getAttribute("aria-label")) ||
          clean(Array.from(el.labels || [],l => l.innerText).join(" ")) || clean(el.alt) ||
          (el.matches("input[type=submit],input[type=button],input[type=reset]") && clean(el.value)) ||
          (!el.matches("input,select,textarea") && clean(el.innerText)) ||
          clean(el.querySelector("img[alt]")?.alt || el.title || el.placeholder || el.name);
      }
      function row(el) {
        const state = {disabled:disabled(el),focused:el.getRootNode().activeElement === el};
        if (el.matches("input[type=radio],input[type=checkbox]")) state.checked = el.checked;
        if (el.readOnly) state.readOnly = true;
        for (const k of ["expanded","selected","checked","pressed","required","invalid","busy"]) {
          const v = el.getAttribute("aria-"+k);
          if (v !== null) state[k] = v === "true" ? true : v === "false" ? false : clean(v,32);
        }
        return {ref:number(el),role:role(el),name:name(el),tag:el.localName,id:clean(el.id),
                classes:Array.from(el.classList).slice(0,16).map(s => clean(s,80)),rect:rect(el),
                value:privateField(el) ? "" : clean(el.value || (el.isContentEditable ? el.innerText : "")),state};
      }
      function tree(max = 200) {
        const rows = [], limit = Math.min(1000,Math.max(0,Math.floor(Number(max)) || 0));
        walk(el => {
          if (rows.length >= limit) return false;
          if (el.closest("[aria-hidden=true]")) return;
          if (role(el) === "text" && !Array.from(el.childNodes).some(n => n.nodeType === 3 && n.textContent.trim())) return;
          if (el.parentElement && interactive(el.parentElement) && !interactive(el)) return;
          rows.push(row(el));
        });
        return rows;
      }
      function hit(x,y) {
        let root = document, found;
        for (let i = 0; i < 32; i++) {
          const el = root.elementFromPoint?.(x,y);
          if (!el || el === found) break;
          found = el;
          if (el.shadowRoot) root = el.shadowRoot;
          else if (el.localName === "iframe" && el.contentDocument) {
            const r = el.getBoundingClientRect();
            x -= r.x + el.clientLeft; y -= r.y + el.clientTop; root = el.contentDocument;
          } else break;
        }
        return found;
      }
      function at(x,y) { const el = hit(x,y); return el ? row(el) : null; }
      const failure = reason => ({ok:false,reason});
      const missing = () => failure("Element is no longer available");
      function act(ref,what,text = "") {
        const el = find(ref);
        if (!el) return missing();
        if (!visible(el)) return failure("Element is not visible");
        if (disabled(el)) return failure("Element is disabled");
        el.scrollIntoView({block:"center",inline:"nearest",behavior:"instant"});
        const r = rect(el), w = view(el), local = el.getBoundingClientRect();
        const x = (Math.max(0,r.x)+Math.min(innerWidth,r.x+r.width))/2;
        const y = (Math.max(0,r.y)+Math.min(innerHeight,r.y+r.height))/2;
        let cover = hit(x,y), topmost = cover;
        while (cover && cover !== el) cover = parent(cover);
        if (!cover) return topmost ? {ok:false,reason:"Covered by another element",cover:row(topmost)} : failure("Element is not visible");
        const send = (Class,type,extra={}) => el.dispatchEvent(new Class(type,{bubbles:true,composed:true,cancelable:true,...extra}));
        const mouse = (type,buttons=0) => send(type.startsWith("pointer") ? w.PointerEvent : w.MouseEvent,type,
          {clientX:local.x+x-r.x,clientY:local.y+y-r.y,buttons,view:w,pointerType:"mouse",isPrimary:true,pointerId:1,
           bubbles:!type.endsWith("enter"),detail:type.endsWith("down") || type.endsWith("up") ? 1 : 0});
        const focus = () => el.focus?.({preventScroll:true});
        const click = () => {
          for (const type of ["pointerover","pointerenter","mouseover","mouseenter","pointermove","mousemove"]) mouse(type);
          if (mouse("pointerdown",1) && mouse("mousedown",1)) focus();
          mouse("pointerup"); mouse("mouseup");
          if (el.click) el.click(); else mouse("click");
        };
        const key = (type,key) => send(w.KeyboardEvent,type,{key,code:key === " " ? "Space" : key.length === 1 ? "Key"+key.toUpperCase() : key});
        function setValue(value) {
          const proto = el.localName === "input" ? w.HTMLInputElement.prototype :
                        el.localName === "textarea" ? w.HTMLTextAreaElement.prototype : w.HTMLSelectElement.prototype;
          Object.getOwnPropertyDescriptor(proto,"value").set.call(el,value);
        }
        try {
          text = String(text ?? "");
          switch (what) {
          case "focus": focus(); if (el.getRootNode().activeElement !== el) return failure("Cannot focus element"); break;
          case "hover":
            for (const type of ["pointerover","pointerenter","mouseover","mouseenter","pointermove","mousemove"]) mouse(type);
            break;
          case "click": click(); break;
          case "check": {
            if (!el.matches("input[type=checkbox],input[type=radio],[role=checkbox],[role=switch]")) return failure("Not a checkable control");
            const checked = () => el.checked ?? (el.getAttribute("aria-checked") === "true");
            const wanted = !["false","0","off"].includes(text);
            if (checked() !== wanted) click();
            if (checked() !== wanted) return failure("Checked state did not change");
            break;
          }
          case "choose": {
            if (el.localName !== "select") return failure("Not a selection control");
            const option = Array.from(el.options).find(o => o.value === text || o.label === text);
            if (!option || option.matches(":disabled")) return failure("Option is unavailable");
            focus(); setValue(option.value); send(w.Event,"input"); send(w.Event,"change"); break;
          }
          case "type": case "clear": {
            if (el.readOnly || el.type === "file" || !(el.isContentEditable || el.matches("textarea,input") && /box$/.test(role(el))))
              return failure("Element is not editable");
            focus();
            const inputType = what === "clear" ? "deleteContentBackward" : "insertText";
            const data = what === "clear" ? null : text;
            if (!send(w.InputEvent,"beforeinput",{inputType,data})) return failure("Input was cancelled");
            if (el.isContentEditable) el.textContent = data || "";
            else setValue(data || "");
            send(w.InputEvent,"input",{inputType,data,cancelable:false}); send(w.Event,"change"); break;
          }
          case "press":
            focus();
            if (key("keydown",text) && key("keypress",text)) {
              if ((text === "Enter" || text === " ") && el.matches("button,a[href],input[type=checkbox]")) el.click();
              else if (text === "Enter" && el.form) el.form.requestSubmit();
            }
            key("keyup",text); break;
          case "submit": {
            const form = el.form || el.closest("form");
            if (!form) return failure("No form");
            if (!form.noValidate && !form.checkValidity()) return failure("Form validation failed");
            w.HTMLFormElement.prototype.requestSubmit.call(form); break;
          }
          case "scroll":
            (el.scrollHeight > el.clientHeight ? el : w).scrollBy({top:Number(text) || (text === "up" ? -1 : 1)*w.innerHeight*0.8,behavior:"instant"});
            break;
          default: return failure("Unknown action");
          }
          return {ok:true,what,ref:Number(ref),element:find(ref) ? row(el) : null};
        } catch (e) { return failure(clean(e.message)); }
      }
      function inspect(ref) {
        const el = find(ref);
        if (!el) return missing();
        const s = style(el), styles = {}, box = {}, attributes = {}, ancestors = [];
        for (const key of ("display position inset zIndex overflow overflowX overflowY width height minWidth maxWidth minHeight maxHeight "+
             "boxSizing flex flexDirection flexWrap alignItems justifyContent gap gridTemplateColumns gridTemplateRows transform "+
             "fontFamily fontWeight fontSize lineHeight letterSpacing color backgroundColor textAlign textOverflow whiteSpace "+
             "wordBreak opacity visibility pointerEvents borderRadius").split(" ")) styles[key] = clean(s[key]);
        for (const key of ["margin","padding","border"]) box[key] = ["Top","Right","Bottom","Left"].map(side => s[key+side+(key === "border" ? "Width" : "")]);
        for (const a of Array.from(el.attributes).slice(0,40))
          if (!/^(value|nonce|srcdoc|on.*)$/i.test(a.name)) attributes[a.name] = clean(a.value);
        for (let p = parent(el); p && ancestors.length < 12; p = parent(p))
          ancestors.push({ref:number(p),tag:p.localName,id:clean(p.id),classes:clean(p.getAttribute("class"))});
        return {...row(el),box,styles,attributes,ancestors,text:privateField(el) ? "" : clean(el.innerText || el.textContent,1000)};
      }
      function contrast(el) {
        const rgb = s => s.match(/^rgb\((\d+),\s*(\d+),\s*(\d+)\)$/)?.slice(1).map(Number);
        const light = channels => channels.reduce((sum,c,i) => {
          c /= 255;
          return sum + [0.2126,0.7152,0.0722][i]*(c <= 0.04045 ? c/12.92 : ((c+0.055)/1.055)**2.4);
        },0);
        const fg = rgb(style(el).color);
        if (!fg) return;
        for (let p = el; p; p = parent(p)) {
          const s = style(p);
          if (s.backgroundImage !== "none" || s.opacity !== "1") return;
          if (s.backgroundColor === "rgba(0, 0, 0, 0)") continue;
          const bg = rgb(s.backgroundColor);
          if (!bg) return;
          const a = light(fg), b = light(bg);
          return (Math.max(a,b)+0.05)/(Math.min(a,b)+0.05);
        }
      }
      function check() {
        const faults = [], targets = [], root = document.documentElement;
        const add = (kind,el,extra={}) => faults.push({kind,ref:number(el),tag:el.localName,
          name:el === root ? "" : el.id ? "#"+el.id : (el.getAttribute("aria-label") || el.textContent || el.getAttribute("alt") || el.getAttribute("name") || el.getAttribute("src") || "").trim().replace(/\s+/g," ").slice(0,40),rect:rect(el),...extra});
        if (!document.querySelector('meta[name="viewport" i]')) add("missingViewport",root);
        if (root.scrollWidth > root.clientWidth+1) add("horizontalOverflow",root,{pixels:root.scrollWidth-root.clientWidth});
        walk(el => {
          if (faults.length >= 200) return false;
          const s = style(el), r = rect(el), doc = el.ownerDocument.documentElement;
          const right = el.getBoundingClientRect().right + view(el).scrollX;
          if (el !== doc && doc.scrollWidth > doc.clientWidth+1 && right > doc.clientWidth+1 && s.position !== "fixed")
            add("overflow",el,{pixels:right-doc.clientWidth});
          if ((/hidden|clip/.test(s.overflowX) && el.clientWidth && el.scrollWidth > el.clientWidth+1 ||
               /hidden|clip/.test(s.overflowY) && el.clientHeight && el.scrollHeight > el.clientHeight+1) && el.textContent.trim())
            add("clippedText",el);
          if (el.localName === "img") {
            if (!el.hasAttribute("alt")) add("missingAlt",el);
            if (el.complete && !el.naturalWidth) add("brokenImage",el);
          }
          if (Array.from(el.childNodes).some(n => n.nodeType === 3 && n.textContent.trim())) {
            const ratio = contrast(el);
            if (ratio < 4.5) add("contrast",el,{ratio:+ratio.toFixed(2)});
          }
          if (!interactive(el) || disabled(el)) return;
          if (r.width < 24 || r.height < 24) add("smallTarget",el);
          for (const t of targets) {
            if (r.x < t.right && r.x+r.width > t.x && r.y < t.bottom && r.y+r.height > t.y &&
                !t.el.contains(el) && !el.contains(t.el)) {
              add("overlap",el,{other:number(t.el)}); break;
            }
          }
          if (targets.length < 500) targets.push({el,x:r.x,y:r.y,right:r.x+r.width,bottom:r.y+r.height});
        },true);
        return faults;
      }
      function unmark() {
        stop?.abort(); stop = null; overlay?.remove(); overlay = null;
        return true;
      }
      function mark(ref) {
        unmark();
        const el = find(ref);
        if (!el) return missing();
        overlay = document.createElement("div");
        overlay.style.cssText = "all:initial!important;position:fixed!important;inset:0!important;pointer-events:none!important;z-index:2147483647!important;contain:strict!important";
        const ring = document.createElement("div");
        overlay.attachShadow({mode:"closed"}).append(ring);
        document.documentElement.append(overlay);
        stop = new AbortController();
        const update = () => {
          if (!find(ref)) return unmark();
          const r = rect(el);
          ring.style.cssText = "position:absolute;pointer-events:none;outline:2px solid #0786ff;left:"+r.x+"px;top:"+r.y+"px;width:"+r.width+"px;height:"+r.height+"px";
        };
        for (let w = view(el); w; w = w === window ? null : w.parent)
          for (const event of ["resize","scroll"]) w.addEventListener(event,update,{capture:true,signal:stop.signal});
        update(); return {ok:true,ref:Number(ref)};
      }
      window.dotPreview = {tree,act,inspect,check,at,mark,unmark};
    })();
    """#

    static let tree = look + "\nreturn window.dotPreview.tree(typeof max === 'undefined' ? 200 : max)"
    static let act = look + "\nreturn window.dotPreview.act(ref,what,typeof text === 'undefined' ? '' : text)"
    static let inspect = look + "\nreturn window.dotPreview.inspect(ref)"
    static let check = look + "\nreturn window.dotPreview.check()"
    static let at = look + "\nreturn window.dotPreview.at(x,y)"
    static let mark = look + "\nreturn window.dotPreview.mark(ref)"
    static let unmark = look + "\nreturn window.dotPreview.unmark()"
}
