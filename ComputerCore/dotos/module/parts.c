/* Loaded by GTK. Until a window is opened there is only a listening socket.
   GTK calls, including the ones that enter another main loop, stay on its thread. */
#include "parts.h"
static I eq(Str a,Str b) { return a==b || (a && b && *a==*b && !g_strcmp0(a,b)); }
#define add g_string_append
#define fmt g_string_append_printf
#define str g_string_new
#define release(s) g_string_free(s,1)
#define type(w) (**(U **)(w))
static I is(P w, Str name) { U t = g_type_from_name(name); return w && t && g_type_is_a(type(w),t); }
static void quote(String *s, Str v) {
  add(s,"\"");
  if (v && g_utf8_validate(v,-1,0)) {
    Str start = v;
    for (; *v; v++) if (*v == '"' || *v == '\\' || (unsigned char)*v < 32) {
      g_string_append_len(s,start,v-start); fmt(s,"\\u%04x",(U)*v); start = v+1;
    }
    add(s,start);
  }
  add(s,"\"");
}
static void word(String *s, Str key, Str v) { if (v && *v) { fmt(s,",\"%s\":",key); quote(s,v); } }
static void number(String *s, Str key, D v) { C t[48]; g_ascii_dtostr(t,sizeof t,v); if ((*t >= '0' && *t <= '9') || (*t == '-' && t[1] >= '0' && t[1] <= '9')) fmt(s,",\"%s\":%s",key,t); }
static void flag(String *s, Str key, I yes) { if (yes) fmt(s,",\"%s\":true",key); }
static void label(String *s, Str v, I underline) {
  if (!v || !*v) return;
  extern C *g_strchomp(C *);
  C *name = g_strdup(v), *out = name;
  while (*v) { if (underline && *v == '_' && v[1]) v++; *out++ = *v++; }
  *out = 0; word(s,"name",g_strchomp(name)); g_free(name);
}
static P self;
static P symbol(Str name) { P f = 0; if (!self) self = g_module_open(0,1); if (self) g_module_symbol(self,name,&f); return f; }
static I peer = -1;
static U reading, writing, pending, hook, mapped, timer, serial, failure;
static String *input, *output;
static void disconnect(void);
/* Never tear down a window in the middle of serializing one of its parts. */
static I failed(P data) { failure=0; disconnect(); return 0; }
static void fail(void) { if (!failure) failure=g_idle_add(failed,0); }
static I drain(I fd,I events,P data) {
  writing = 0;
  while (output->len) {
    I n = send(fd,output->s,output->len,0x4000);
    if (n < 0 && *__errno_location() == 4) continue;
    if (n <= 0) { if (*__errno_location() == 11) writing = g_unix_fd_add(fd,4,drain,0); else fail(); break; }
    g_string_erase(output,0,n);
  }
  return 0;
}
static void emit(String *s) {
  if (peer >= 0 && !failure) {
    add(output,s->s); add(output,"\n");
    if (output->len > 16777216) fail();
    else if (!writing) drain(peer,0,0);
  }
  release(s);
}
static void done(Str n,Str why) {
  if (!n || !*n) return;
  String *s = str("{\"t\":\"done\",\"n\":"); add(s,n); word(s,"error",why); add(s,"}"); emit(s);
}

typedef struct Window Window;
typedef struct Part Part;
struct Part {
  Part *next; Window *owner; P w, key; Str kind; U seen, popupSeen, hash, signals[16], count;
  C id[32], *text; I rev, start, end, size, from, amount, total, bare, dirty, menu, more;
  U rows, parent, place, accel, published;
};
struct Window {
  Window *next; U xid, seq, stamp; P top, index, popup; Part *parts;
  I dirty, menu, x, y, bare; U fill, menuHash; C menuID[32];
};
static Window *windows;
static I refresh(P unused);
static void changed(Part *p) {
  p->dirty = p->owner->dirty = 1;
  if (!timer) timer = g_timeout_add(40,refresh,0);
}
static void signal(Part *p,Str name) {
  if (p->count < 16 && g_signal_lookup(name,type(p->w)))
    p->signals[p->count++] = g_signal_connect_data(p->w,name,changed,p,0,2);
}
static U identity(P w) {
  U id = (U)g_object_get_data(w,"dot-part-id");
  if (!id) g_object_set_data(w,"dot-part-id",(P)(id = ++serial));
  return id;
}
static Part *watch(Window *d,P w,Str k) {
  Part *p = g_hash_table_lookup(d->index,w);
  if (!p || !p->w) {
    p = g_malloc0(sizeof *p); p->key = p->w = w; p->owner = d; p->dirty = 1; p->start = -1;
    p->next = d->parts; d->parts = p; g_hash_table_insert(d->index,w,p);
    g_object_add_weak_pointer(w,&p->w);
    if (k) {
      g_snprintf(p->id,sizeof p->id,"%d.%u",getpid(),identity(w));
      signal(p,"notify"); signal(p,"map"); signal(p,"unmap"); signal(p,"destroy"); signal(p,"size-allocate"); signal(p,"state-flags-changed");
      if (is(w,"GtkContainer")) { signal(p,"add"); signal(p,"remove"); }
      if (is(w,"GtkListBox")) signal(p,"selected-rows-changed");
      if (is(w,"GtkFlowBox")) signal(p,"selected-children-changed");
      if (is(w,"GtkEntry") || is(w,"GtkComboBox")) signal(p,"changed");
      if (is(w,"GtkTreeView")) { signal(p,"row-expanded"); signal(p,"row-collapsed"); signal(p,"columns-changed"); }
      signal(p,"selection-changed"); signal(p,"toggled"); signal(p,"value-changed"); signal(p,"switch-page"); signal(p,"day-selected");
    } else if (is(w,"GtkTreeModel")) {
      signal(p,"row-changed"); signal(p,"row-inserted"); signal(p,"row-deleted"); signal(p,"rows-reordered"); signal(p,"row-has-child-toggled");
    } else { signal(p,"changed"); signal(p,"mark-set"); signal(p,"toggled"); }
  }
  p->seen = d->stamp; p->kind = k; return p;
}
static void drop(Part *p) {
  // The weak pointer may have cleared, or GTK may already have reused the
  // address for a different object. Remove only our own entry.
  if (g_hash_table_lookup(p->owner->index,p->key)==p) g_hash_table_remove(p->owner->index,p->key);
  if (p->w) {
    P w = p->w; g_object_remove_weak_pointer(w,&p->w);
    if (p->accel && g_signal_handler_is_connected(w,p->accel)) g_signal_handler_disconnect(w,p->accel);
    for (U i=0;i<p->count;i++) if (g_signal_handler_is_connected(w,p->signals[i])) g_signal_handler_disconnect(w,p->signals[i]);
    if (p->bare && !gtk_widget_in_destruction(w)) gtk_widget_show(w);
  }
  g_free(p->text); g_free(p);
}
static void weak(P *slot,P w) {
  if (*slot) g_object_remove_weak_pointer(*slot,slot);
  *slot = w; if (w) g_object_add_weak_pointer(w,slot);
}
static void leave(Window *d) {
  Window **link = &windows; while (*link && *link != d) link = &(*link)->next;
  if (!*link) return;
  *link = d->next;
  if (!windows && hook) { g_signal_remove_emission_hook(mapped,hook); hook = 0; }
  weak(&d->top,0);
  if (d->popup) { P m = d->popup; weak(&d->popup,0); gtk_menu_popdown(m); }
  while (d->parts) { Part *p = d->parts; d->parts = p->next; drop(p); }
  g_hash_table_destroy(d->index); g_free(d);
  if (!windows && timer) { g_source_remove(timer); timer = 0; }
}
static Window *window(U xid) { for (Window *d=windows;d;d=d->next) if (d->xid == xid) return d; return 0; }
static Str kind(P w) {
  static const Str map[][2] = {
    {"GtkWindow","window"},{"VteTerminal","terminal"},{"FmSidePane","sidebar"},
    {"FmPathEntry","entry"},{"FmPathBar","toolbar"},{"ExoIconView","icons"},{"GtkIconView","icons"},
    {"GtkTreeView","tree"},{"FmStandardView","scroll"},{"FmFolderView","scroll"},{"GtkStatusbar","status"},{"GtkSearchEntry","search"},
    {"GtkSpinButton","spin"},{"GtkEntry","entry"},{"GtkSourceView","text"},{"GtkTextView","text"},{"GtkComboBox","combo"},
    {"GtkColorButton","color"},{"GtkColorChooser","color"},{"GtkFontButton","font"},{"GtkFontChooser","font"},{"GtkFileChooser","file"},
    {"GtkRadioButton","radio"},{"GtkCheckButton","check"},{"GtkToggleButton","toggle"},{"GtkLinkButton","link"},
    {"GtkButton","button"},{"GtkSwitch","switch"},{"GtkScale","slider"},{"GtkProgressBar","progress"},
    {"GtkLevelBar","progress"},{"GtkSpinner","busy"},{"GtkMenuBar","menubar"},{"GtkMenu","menu"},
    {"GtkSeparatorMenuItem","separator"},{"GtkMenuItem","item"},{"GtkSeparatorToolItem","separator"},
    {"GtkToggleToolButton","toggle"},{"GtkToolButton","button"},{"GtkToolbar","toolbar"},{"GtkHeaderBar","toolbar"},
    {"GtkActionBar","toolbar"},{"GtkStackSwitcher","tabs"},{"GtkNotebook","tabs"},{"GtkStack","tabs"},
    {"GtkListBox","list"},{"GtkFlowBox","icons"},{"GtkPaned","split"},{"GtkExpander","expander"},
    {"GtkFrame","frame"},{"GtkCalendar","date"},{"GtkInfoBar","frame"},{"GtkLabel","label"},
    {"GtkImage","image"},{"GtkDrawingArea","canvas"},{"GtkSeparator","separator"},{"GtkGrid","grid"},
    {"GtkScrolledWindow","scroll"},{"GtkContainer","box"},{0,"other"}
  };
  U t = type(w);
  for (I i=0;;i++) {
    if (!map[i][0]) return map[i][1];
    U base = g_type_from_name(map[i][0]); if (base && g_type_is_a(t,base)) return map[i][1];
  }
}
static P childOf(P w,Str name,I depth) {
  if (!w || depth > 7) return 0;
  if (is(w,name)) return w;
  if (!is(w,"GtkContainer")) return 0;
  List *all = gtk_container_get_children(w); P found = 0;
  for (List *l=all;l && !found;l=l->next) found = childOf(l->data,name,depth+1);
  g_list_free(all); return found;
}
static Str caption(P w) { P lab = childOf(w,"GtkLabel",0); return lab ? gtk_label_get_text(lab) : ""; }
static void icon(String *s,P image) {
  if (!is(image,"GtkImage")) return;
  C *name = 0, *stock = 0; g_object_get(image,"icon-name",&name,"stock",&stock,(P)0);
  if (!name && !stock) {
    P themed = 0; g_object_get(image,"gicon",&themed,(P)0);
    if (is(themed,"GThemedIcon")) { Str *names = g_themed_icon_get_names(themed); if (names) word(s,"icon",*names); }
    if (themed) g_object_unref(themed);
  } else word(s,"icon",name ? name : stock);
  g_free(name); g_free(stock);
}
static void textPart(Part *,I);
static void table(Part *,String *);
static void rows(Part *,I);
static void combo(Part *,String *);
static void tabs(String *s,P w) {
  if (is(w,"GtkStackSwitcher")) { w = gtk_stack_switcher_get_stack(w); if (!w) return; }
  I current = -1; add(s,",\"opts\":[");
  if (is(w,"GtkNotebook")) {
    current = gtk_notebook_get_current_page(w);
    for (I i=0;i<gtk_notebook_get_n_pages(w);i++) {
      P page = gtk_notebook_get_nth_page(w,i);
      if (i) add(s,","); quote(s,caption(gtk_notebook_get_tab_label(w,page)));
    }
  } else {
    List *all = gtk_container_get_children(w); I i = 0;
    for (List *l=all;l;l=l->next,i++) {
      C *title = 0; gtk_container_child_get(w,l->data,"title",&title,(P)0);
      if (gtk_stack_get_visible_child(w) == l->data) current = i;
      if (i) add(s,","); quote(s,title); g_free(title);
    }
    g_list_free(all);
  }
  fmt(s,"],\"n\":%d",current);
}
typedef struct { Window *d; String *s; } Status;
static void statusWord(P w,P data) {
  Status *b=data;
  if (!gtk_widget_get_visible(w)) return;
  if (is(w,"GtkLabel")) {
    watch(b->d,w,"label"); Str text=gtk_label_get_text(w);
    if (text && *text) { if (b->s->len) add(b->s,"  "); add(b->s,text); }
  } else if (is(w,"GtkContainer")) gtk_container_forall(w,statusWord,b);
}
/* Every item of a menu made from a model is a check item to GTK, whether it can be checked or not. What it really is
   (0 a command, 1 a check, 2 a choice) the item says itself. */
static I modelRole(P w) {
  if (!is(w,"GtkModelMenuItem")) return -1;
  I role=0; g_object_get(w,"action-role",&role,(P)0); return role==1 || role==2 ? role : 0;
}
/* Some programs, as Mousepad, put a box or a dot of their own into a plain item instead. */
static P ownMark(P w) {
  if (!is(w,"GtkMenuItem") || is(w,"GtkCheckMenuItem")) return 0;
  P box=childOf(w,"GtkCheckButton",0); return box ? box : childOf(w,"GtkCheckMenuItem",0);
}
static void describe(Part *p,String *s) {
  P w=p->w, top=p->owner->top; Str k=p->kind;
  Box r; gtk_widget_get_allocation(w,&r); I z=gtk_widget_get_scale_factor(w);
  if (gtk_widget_translate_coordinates(w,top,0,0,&r.x,&r.y)) fmt(s,",\"rect\":[%d,%d,%d,%d]",r.x*z,r.y*z,r.w*z,r.h*z);
  flag(s,"off",!gtk_widget_is_sensitive(w)); flag(s,"hidden",!gtk_widget_get_visible(w) && !p->bare && !eq(k,"menu"));
  flag(s,"focus",gtk_window_get_focus(top)==w); flag(s,"default",gtk_widget_has_default(w));
  P style = gtk_widget_get_style_context(w);
  flag(s,"danger",gtk_style_context_has_class(style,"destructive-action")); flag(s,"bold",gtk_style_context_has_class(style,"title") || gtk_style_context_has_class(style,"heading"));
  C *tip = gtk_widget_get_tooltip_text(w); word(s,"tip",tip); g_free(tip);
  if (is(w,"GtkOrientable")) word(s,"side",gtk_orientable_get_orientation(w) ? "column" : "row");
  if (w==top) word(s,"name",gtk_window_get_title(w));
  else if (eq(k,"label")) { word(s,"text",gtk_label_get_text(w)); flag(s,"wrap",gtk_label_get_line_wrap(w)); }
  else if (eq(k,"status")) { Status b={p->owner,str(0)}; gtk_container_forall(w,statusWord,&b); word(s,"text",b.s->s); release(b.s); }
  else if (eq(k,"image")) icon(s,w);
  else if (eq(k,"item")) {
    Str name=gtk_menu_item_get_label(w); label(s,name ? name : caption(w),gtk_menu_item_get_use_underline(w));
    P sub=gtk_menu_item_get_submenu(w); flag(s,"submenu",sub!=0);
    if (sub) { List *l=gtk_container_get_children(sub); flag(s,"filled",l!=0); g_list_free(l); }
    P lab=childOf(w,"GtkAccelLabel",0); U key=0,mods=0;
    if (lab) gtk_accel_label_get_accel(lab,&key,&mods);
    if (!key) {
      extern Str gtk_menu_item_get_accel_path(P), gtk_action_get_accel_path(P);
      extern I gtk_accel_map_lookup_entry(Str,P); extern P gtk_activatable_get_related_action(P);
      Str path=gtk_menu_item_get_accel_path(w);
      P action=gtk_activatable_get_related_action(w);
      if (!path && action) path=gtk_action_get_accel_path(action);
      U accel[3]; if (path && gtk_accel_map_lookup_entry(path,accel)) { key=accel[0]; mods=accel[1]; }
    }
    if (key) { C *keys=gtk_accelerator_get_label(key,mods); word(s,"keys",keys); g_free(keys); }
    icon(s,childOf(w,"GtkImage",0));
  } else if (is(w,"GtkToolButton")) {
    label(s,gtk_tool_button_get_label(w),1); Str picture=gtk_tool_button_get_icon_name(w); if (!picture) picture=gtk_tool_button_get_stock_id(w); if (picture) word(s,"icon",picture); else icon(s,childOf(w,"GtkImage",0));
    if (is(w,"GtkToggleToolButton")) { I active=0; g_object_get(w,"active",&active,(P)0); fmt(s,",\"v\":%s",active?"true":"false"); }
  } else if (eq(k,"color")) {
    Color c; gtk_color_chooser_get_rgba(w,&c); fmt(s,",\"v\":\"#%02x%02x%02x%02x\"",(U)(c.r*255+.5),(U)(c.g*255+.5),(U)(c.b*255+.5),(U)(c.a*255+.5));
  } else if (eq(k,"font")) { C *v=gtk_font_chooser_get_font(w); word(s,"v",v); g_free(v); }
  else if (is(w,"GtkButton")) { Str name=gtk_button_get_label(w); if (name && g_str_has_prefix(name,"gtk-")) name=0; label(s,name ? name : caption(w),name && gtk_button_get_use_underline(w)); icon(s,gtk_button_get_image(w)); }
  else if (is(w,"GtkEntry")) {
    I secret=!gtk_entry_get_visibility(w); flag(s,"secret",secret);
    if (!secret) word(s,"text",gtk_entry_get_text(w)); word(s,"hint",gtk_entry_get_placeholder_text(w));
    if (!gtk_editable_get_editable(w)) add(s,",\"edit\":false");
  } else if (eq(k,"text")) {
    watch(p->owner,gtk_text_view_get_buffer(w),0);
    if (!gtk_text_view_get_editable(w)) add(s,",\"edit\":false");
  } else if (eq(k,"combo")) combo(p,s);
  else if (eq(k,"tabs")) tabs(s,w);
  else if (eq(k,"progress")) {
    if (is(w,"GtkLevelBar")) { number(s,"least",gtk_level_bar_get_min_value(w)); number(s,"most",gtk_level_bar_get_max_value(w)); number(s,"v",gtk_level_bar_get_value(w)); }
    else number(s,"v",gtk_progress_bar_get_fraction(w));
  } else if (eq(k,"date")) { U y,m,d; gtk_calendar_get_date(w,&y,&m,&d); fmt(s,",\"v\":\"%04u-%02u-%02u\"",y,m+1,d); }
  else if (eq(k,"expander")) { label(s,gtk_expander_get_label(w),1); fmt(s,",\"v\":%s",gtk_expander_get_expanded(w)?"true":"false"); }
  else if (is(w,"GtkFrame")) word(s,"name",gtk_frame_get_label(w));
  if (eq(k,"spin") || eq(k,"slider")) {
    P a=eq(k,"spin") ? gtk_spin_button_get_adjustment(w) : gtk_range_get_adjustment(w);
    number(s,"least",gtk_adjustment_get_lower(a)); number(s,"most",gtk_adjustment_get_upper(a)); number(s,"step",gtk_adjustment_get_step_increment(a)); number(s,"v",gtk_adjustment_get_value(a));
    if (eq(k,"spin")) fmt(s,",\"digits\":%d",gtk_spin_button_get_digits(w));
  }
  if (is(w,"GtkFileChooser")) { C *file=gtk_file_chooser_get_filename(w); word(s,"v",file); g_free(file); }
  I on=-1; List *group=0;
  if (is(w,"GtkToggleButton")) on=gtk_toggle_button_get_active(w);
  I role=modelRole(w);
  if (role && is(w,"GtkCheckMenuItem")) on=gtk_check_menu_item_get_active(w);
  P own=ownMark(w);
  if (own) {
    watch(p->owner,own,0); if (is(own,"GtkCheckButton")) on=gtk_toggle_button_get_active(own);
    else { on=gtk_check_menu_item_get_active(own); if (gtk_check_menu_item_get_draw_as_radio(own)) role=2; }
  }
  if (eq(k,"switch")) on=gtk_switch_get_active(w);
  if (on>=0) fmt(s,",\"v\":%s",on?"true":"false");
  if (is(w,"GtkRadioButton")) group=gtk_radio_button_get_group(w);
  if (is(w,"GtkRadioMenuItem")) group=gtk_radio_menu_item_get_group(w);
  if (group) { while (group->next) group=group->next; fmt(s,",\"group\":\"%d.%u\"",getpid(),identity(group->data)); }
  else if (role==2) fmt(s,",\"group\":\"%d.%u\"",getpid(),identity(gtk_widget_get_parent(w)));
  if (is(w,"GtkTreeView") || eq(k,"icons") || eq(k,"list")) table(p,s);
}

typedef struct { Window *d; String *nodes; Part *parent; I at, depth, full, popup; } Walk;
static void bare(Part *p);
static I buttonBar(P w,Part *parent) {
  if (!parent || !is(w,"GtkBox") || gtk_orientable_get_orientation(w) || !is(parent->w,"GtkBox") || !gtk_orientable_get_orientation(parent->w)) return 0;
  List *siblings=gtk_container_get_children(parent->w), *l=siblings;
  while (l && l->data!=w) l=l->next;
  P next=l && l->next ? l->next->data : 0; g_list_free(siblings);
  if (!is(next,"GtkScrolledWindow") && !is(next,"GtkPaned") && !is(next,"GtkNotebook")) return 0;
  List *all=gtk_container_get_children(w); I buttons=0;
  for (l=all;l;l=l->next) {
    if (is(l->data,"GtkButton")) buttons++;
    else if (!is(l->data,"GtkSeparator")) { buttons=0; break; }
  }
  g_list_free(all); return buttons>=2;
}
static void walk(P w,P data) {
  Walk *a=data; Window *d=a->d;
  if (!w || a->depth>64 || gtk_widget_in_destruction(w)) return;
  Part *p=g_hash_table_lookup(d->index,w);
  if (p && p->w && (a->popup?p->popupSeen:p->seen)==d->stamp) return;
  I shared=a->popup && p && p->w && p->seen==d->stamp;
  Str k=p && p->w ? p->kind : kind(w);
  if ((eq(k,"tree") || eq(k,"table") || eq(k,"list")) && is(w,"GtkTreeView")) {
    k="tree"; P m=0; g_object_get(w,"model",&m,(P)0);
    if (m && (gtk_tree_model_get_flags(m)&2)) { List *c=gtk_tree_view_get_columns(w); k=c && c->next ? "table" : "list"; g_list_free(c); }
    if (m) g_object_unref(m);
  }
  if (eq(k,"box") && a->parent && eq(a->parent->kind,"tabs")) k="page";
  if (eq(k,"box") && buttonBar(w,a->parent)) k="toolbar";
  p=watch(d,w,k); p->menu=a->popup && !shared;
  if (a->popup) p->popupSeen=d->stamp;
  if (d->bare && !p->bare) bare(p);
  if (is(w,"GtkScrollbar")) return;
  if (eq(k,"box")) {
    List *l=gtk_container_get_children(w);
    if (l && !l->next) { P child=l->data; g_list_free(l); walk(child,a); return; }
    g_list_free(l);
  }
  U parent=a->parent?(U)a->parent->w:0, place=a->at++;
  p->published=d->stamp;
  I fill=d->fill && d->fill==identity(w);
  // The labels of hundreds of menu items need no work for each keystroke.
  if (!a->full && !fill && !p->dirty && p->hash && p->parent==parent && p->place==place &&
      (eq(k,"item") || eq(k,"separator")) && (!eq(k,"item") || !gtk_menu_item_get_submenu(w))) return;
  if (!shared) { p->parent=parent; p->place=place; }
  String *s=str("{"); fmt(s,"\"id\":\"%s\",\"at\":%u,\"kind\":\"%s\"",p->id,place,k);
  if (a->parent) word(s,"in",a->parent->id);
  describe(p,s); add(s,"}");
  U hash=g_str_hash(s->s);
  if (a->full || fill || hash!=p->hash) { if (a->nodes->len) add(a->nodes,","); add(a->nodes,s->s); if (!shared) p->hash=hash; }
  release(s);
  Walk b={d,a->nodes,p,0,a->depth+1,a->full || fill,a->popup};
  if (eq(k,"item")) walk(gtk_menu_item_get_submenu(w),&b);
  else if (eq(k,"combo")) { P entry=gtk_bin_get_child(w); if (is(entry,"GtkEntry")) walk(entry,&b); }
  else if (is(w,"GtkNotebook")) {
    for (I i=0;i<gtk_notebook_get_n_pages(w);i++) walk(gtk_notebook_get_nth_page(w,i),&b);
  } else if (is(w,"GtkContainer") && !is(w,"GtkButton") && !is(w,"GtkToolButton") && !is(w,"GtkEntry") &&
             !is(w,"GtkTreeView") && !eq(k,"combo") && !eq(k,"text") && !eq(k,"status") && !eq(k,"icons") && !eq(k,"list") &&
             !eq(k,"color") && !eq(k,"font") && !is(w,"GtkFileChooserButton") && !is(w,"GtkStackSwitcher"))
    gtk_container_forall(w,walk,&b);
}
static void snapshot(Window *d,I full) {
  if (!d->top || gtk_widget_in_destruction(d->top)) return;
  d->stamp++; d->dirty=0;
  String *nodes=str(0), *cut=str(0), *menu=str(0);
  Walk a={d,nodes,0,0,0,full,0}; walk(d->top,&a); d->fill=0;
  if (d->popup && gtk_widget_get_mapped(d->popup)) {
    Walk b={d,menu,0,0,0,1,1}; walk(d->popup,&b);
    U hash=g_str_hash(menu->s);
    if (d->menu || d->menuHash!=hash) {
      d->menuHash=hash;
      String *s=str(0); fmt(s,"{\"t\":\"menu\",\"win\":%u,\"id\":\"%s\",\"at\":[%d,%d],\"nodes\":[%s]}",d->xid,d->menuID,d->x,d->y,menu->s);
      emit(s); d->menu=0;
    }
  } else if (*d->menuID) {
    String *s=str(0); fmt(s,"{\"t\":\"menu\",\"win\":%u,\"id\":\"%s\",\"gone\":true}",d->xid,d->menuID); emit(s);
    weak(&d->popup,0); *d->menuID=0;
  }
  for (Part **at=&d->parts;*at;) {
    Part *p=*at;
    if (p->hash && !p->menu && p->published!=d->stamp) {
      if (cut->len) add(cut,","); quote(cut,p->id); p->hash=0;
    }
    if (p->seen==d->stamp && p->w) { at=&p->next; continue; }
    *at=p->next; drop(p);
  }
  if (nodes->len || cut->len || full) {
    String *s=str(0); fmt(s,"{\"t\":\"put\",\"win\":%u,\"seq\":%u,%s\"nodes\":[%s],\"cut\":[%s]}",d->xid,++d->seq,full?"\"full\":true,":"",nodes->s,cut->s); emit(s);
  }
  release(nodes); release(cut); release(menu);
  for (Part *p=d->parts;p;p=p->next) if (p->w && p->kind) {
    if (eq(p->kind,"text")) {
      Part *buffer=g_hash_table_lookup(d->index,gtk_text_view_get_buffer(p->w));
      if (full || p->dirty || !buffer || buffer->dirty) textPart(p,full);
    } else if ((eq(p->kind,"entry") || eq(p->kind,"search")) && (p->dirty || full)) textPart(p,full);
    if (p->amount) rows(p,0);
  }
  for (Part *p=d->parts;p;p=p->next) p->dirty=0;
}
static I refresh(P unused) {
  timer=0;
  for (Window *d=windows;d;d=d->next) if (d->dirty) snapshot(d,0);
  return 0;
}
/* Some menus are owned only until selection-done. Moving the popup off the
   screen keeps the application's actions alive until the native menu closes. */
static I popped(P hint,U n,const Value *v,P data) {
  P w=n ? g_value_get_object(v) : 0;
  if (!is(w,"GtkMenu")) return 1;
  P attach=gtk_menu_get_attach_widget(w);
  if (is(attach,"GtkMenuItem") && is(gtk_widget_get_parent(attach),"GtkMenu")) return 1;
  P top=attach ? gtk_widget_get_toplevel(attach) : 0;
  for (Window *d=windows;d;d=d->next) if (d->top && (d->top==top || (!top && gtk_window_is_active(d->top)))) {
    if (*d->menuID && d->popup!=w) {
      String *s=str(0); fmt(s,"{\"t\":\"menu\",\"win\":%u,\"id\":\"%s\",\"gone\":true}",d->xid,d->menuID); emit(s);
    }
    weak(&d->popup,w); d->menu=d->dirty=1;
    g_snprintf(d->menuID,sizeof d->menuID,"%d.%u",getpid(),identity(w));
    P g=gtk_widget_get_window(gtk_widget_get_toplevel(w));
    if (g) { gdk_window_get_origin(g,&d->x,&d->y); gdk_window_move(g,-30000,-30000); }
    if (!timer) timer=g_timeout_add(40,refresh,0);
    break;
  }
  return 1;
}
static Window *openWindow(U id) {
  Window *d=window(id); if (d) return d;
  List *all=gtk_window_list_toplevels();
  for (List *l=all;l;l=l->next) {
    P w=l->data, g=gtk_widget_get_window(w);
    if (g && gdk_x11_window_get_xid(g)==id) {
      d=g_malloc0(sizeof *d); d->xid=id; weak(&d->top,w); d->index=g_hash_table_new(0,0); d->next=windows; windows=d;
      if (!hook) { mapped=g_signal_lookup("map",gtk_widget_get_type()); hook=g_signal_add_emission_hook(mapped,0,popped,0,0); }
      break;
    }
  }
  g_list_free(all); return d;
}
#include "parts2.c"

static void disconnect(void) {
  if (peer<0) return;
  close(peer); peer=-1;
  if (failure) { g_source_remove(failure); failure=0; }
  if (reading) g_source_remove(reading);
  if (writing) g_source_remove(writing);
  if (pending) g_source_remove(pending);
  reading=writing=pending=0;
  release(input); release(output);
  while (windows) leave(windows);
}
static I dispatch(P data) {
  pending=0;
  C *end=memchr(input->s,'\n',input->len); if (!end) return 0;
  *end=0; C **f=g_strsplit(input->s,"\t",-1);
  g_string_erase(input,0,end-input->s+1);
  /* Another command must be able to run even inside gtk_dialog_run. */
  if (memchr(input->s,'\n',input->len)) pending=g_idle_add(dispatch,0);
  I count=0;
  while (f[count]) { C *old=f[count]; f[count++]=g_strcompress(old); g_free(old); }
  if (count>=16) command(f);
  g_strfreev(f); return 0;
}
static I receive(I fd,I events,P data) {
  C buf[16384]; I n=recv(fd,buf,sizeof buf,0);
  if (n<0 && (*__errno_location()==11 || *__errno_location()==4)) return 1;
  if (n<=0 || input->len>4194304) { reading=0; disconnect(); return 0; }
  g_string_append_len(input,buf,n);
  if (!pending && memchr(input->s,'\n',input->len)) pending=g_idle_add(dispatch,0);
  return 1;
}
static I acceptPeer(I fd,I events,P data) {
  I c=accept(fd,0,0); if (c<0) return 1;
  U cred[3],len=sizeof cred;
  if (peer>=0 || getsockopt(c,1,17,cred,&len) || len!=sizeof cred || cred[1]!=geteuid() ||
      fcntl(c,2,1)<0 || fcntl(c,4,2048)<0) { close(c); return 1; }
  peer=c; input=str(0); output=str(0); reading=g_unix_fd_add(c,1,receive,0); return 1;
}
void parts_begin(void) {
  if (!g_file_test("/run/dot",4)) return;
  if (mkdir("/run/dot/ui",0700) && *__errno_location()!=17) return;
  struct { unsigned short family; C path[108]; } addr={1,{0}};
  g_snprintf(addr.path,sizeof addr.path,"/run/dot/ui/%d",getpid());
  I fd=socket(1,1|2048|524288,0); if (fd<0) return;
  unlink(addr.path);
  if (bind(fd,&addr,sizeof addr) || listen(fd,4)) { close(fd); return; }
  g_unix_fd_add(fd,1,acceptPeer,0);
}
