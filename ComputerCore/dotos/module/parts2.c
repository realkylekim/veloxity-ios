/* Text is indexed in Unicode characters, just as GtkTextIter is. */
static void textPart(Part *p,I full) {
  P w=p->w; I a,b,n; C *now;
  if (is(w,"GtkEntry")) {
    if (!gtk_entry_get_visibility(w)) { g_free(p->text); p->text=0; return; }
    if (!gtk_editable_get_selection_bounds(w,&a,&b)) a=b=gtk_editable_get_position(w);
    now=g_strdup(gtk_entry_get_text(w)); n=g_utf8_strlen(now,-1);
  } else {
    P buf=gtk_text_view_get_buffer(w); Iter i,j;
    gtk_text_buffer_get_iter_at_mark(buf,&i,gtk_text_buffer_get_selection_bound(buf)); a=gtk_text_iter_get_offset(&i);
    gtk_text_buffer_get_iter_at_mark(buf,&j,gtk_text_buffer_get_insert(buf)); b=gtk_text_iter_get_offset(&j);
    n=gtk_text_buffer_get_char_count(buf);
    gtk_text_buffer_get_iter_at_offset(buf,&i,0); gtk_text_buffer_get_iter_at_offset(buf,&j,n>400000?400000:n);
    now=gtk_text_buffer_get_slice(buf,&i,&j,1);
  }
  if (!p->text) full=1;
  if (full || n!=p->size || !eq(now,p->text)) {
    I from=0, to=0; C *start=now, *end=now+strlen(now);
    if (!full) {
      C *old=p->text, *last=old+strlen(old);
      while (*start && *start==*old) { start++; old++; }
      while (((U)*start&192)==128) { start--; old--; }
      while (end>start && last>old && end[-1]==last[-1]) { end--; last--; }
      while (((U)*end&192)==128) { end++; last++; }
      from=g_utf8_strlen(now,start-now); to=from+g_utf8_strlen(old,last-old);
    }
    String *s=str(0); fmt(s,"{\"t\":\"text\",\"id\":\"%s\",\"rev\":%d,\"from\":%d,\"to\":%d,\"size\":%d,\"put\":",p->id,++p->rev,from,to,n);
    C saved=*end; *end=0; quote(s,start); *end=saved; flag(s,"more",n>400000); add(s,"}");
    g_free(p->text); p->text=now; p->size=n; emit(s);
  } else g_free(now);
  if (a>b) { I t=a; a=b; b=t; }
  if (full || a!=p->start || b!=p->end) {
    String *s=str(0); fmt(s,"{\"t\":\"mark\",\"id\":\"%s\",\"from\":%d,\"to\":%d}",p->id,a,b); p->start=a; p->end=b; emit(s);
  }
}
static void edit(Part *p,C **f,I mark) {
  P w=p->w; I a=atoi(f[6]), b=atoi(f[7]), entry=is(w,"GtkEntry");
  if (!entry && !is(w,"GtkTextView")) { done(f[1],"This control does not take text."); return; }
  if (entry && !gtk_entry_get_visibility(w)) { done(f[1],"Use value for a password."); return; }
  textPart(p,0);
  if (!mark && atoi(f[5])!=p->rev) { done(f[1],"The text changed. Read it again."); textPart(p,1); return; }
  if (a<0 || b<a || b>p->size) { done(f[1],"That range is outside the text."); return; }
  if (!mark && !(entry?gtk_editable_get_editable(w):gtk_text_view_get_editable(w))) { done(f[1],"This text is read only."); return; }
  if (entry) {
    if (mark) gtk_editable_select_region(w,a,b);
    else {
      if (a!=b) gtk_editable_delete_text(w,a,b);
      if (*f[8]) gtk_editable_insert_text(w,f[8],-1,&a);
      gtk_editable_select_region(w,a,a);
    }
  } else {
    P buf=g_object_ref(gtk_text_view_get_buffer(w)); Iter i,j;
    gtk_text_buffer_get_iter_at_offset(buf,&i,a); gtk_text_buffer_get_iter_at_offset(buf,&j,b);
    if (mark) gtk_text_buffer_select_range(buf,&j,&i);
    else {
      gtk_text_buffer_begin_user_action(buf);
      I ok=a==b || gtk_text_buffer_delete_interactive(buf,&i,&j,1);
      if (ok && *f[8]) ok=gtk_text_buffer_insert_interactive(buf,&i,f[8],-1,1);
      if (ok) gtk_text_buffer_select_range(buf,&i,&i);
      gtk_text_buffer_end_user_action(buf);
      if (!ok) { g_object_unref(buf); done(f[1],"This range is read only."); return; }
    }
    g_object_unref(buf);
  }
  done(f[1],0);
}

static P folder(P w) { for (;w;w=gtk_widget_get_parent(w)) if (is(w,"FmFolderView")) return w; return 0; }
static P model(P w) {
  P m=0;
  if (is(w,"GtkTreeView") || is(w,"GtkIconView") || is(w,"ExoIconView")) g_object_get(w,"model",&m,(P)0);
  return m;
}
static C *cellText(P m,P iter,I col) {
  C *t=0;
  if (col>=0 && col<gtk_tree_model_get_n_columns(m) && gtk_tree_model_get_column_type(m,col)==64) gtk_tree_model_get(m,iter,col,&t,-1);
  return t;
}
static I firstText(P m) {
  if (is(m,"FmFolderModel")) return 2;
  for (I i=0;i<gtk_tree_model_get_n_columns(m);i++) if (gtk_tree_model_get_column_type(m,i)==64) return i;
  return -1;
}
static void combo(Part *p,String *s) {
  P w=p->w,m=gtk_combo_box_get_model(w); if (!m) return;
  watch(p->owner,m,0); I col=gtk_combo_box_get_entry_text_column(w); if (col<0) col=firstText(m);
  add(s,",\"opts\":["); Iter it;
  for (I i=0;i<2048 && gtk_tree_model_iter_nth_child(m,&it,0,i);i++) {
    C *v=cellText(m,&it,col); if (i) add(s,","); quote(s,v); g_free(v);
  }
  fmt(s,"],\"n\":%d",gtk_combo_box_get_active(w));
}
static void columns(String *s,P w,P m,P it) {
  I first=1, check=-1, progress=-1, at=0, sorted=-1, down=0;
  List *all=is(w,"GtkTreeView") ? gtk_tree_view_get_columns(w) : 0;
  add(s,it?",\"c\":[":",\"cols\":[");
  for (List *l=all;l;l=l->next) {
    P col=l->data; if (!gtk_tree_view_column_get_visible(col)) continue;
    if (it) gtk_tree_view_column_cell_set_cell_data(col,m,it,0,0);
    List *cells=gtk_cell_layout_get_cells(col); Str k="icon"; C *t=0; I editable=0;
    for (List *link=cells;link;link=link->next) {
      P r=link->data;
      if (is(r,"GtkCellRendererText")) { k="text"; g_free(t); g_object_get(r,"text",&t,"editable",&editable,(P)0); }
      if (is(r,"GtkCellRendererToggle")) { k="check"; g_object_get(r,"active",&check,"activatable",&editable,(P)0); }
      if (is(r,"GtkCellRendererProgress")) { k="progress"; g_object_get(r,"value",&progress,(P)0); }
    }
    if (!it && gtk_tree_view_column_get_sort_indicator(col)) { sorted=at; down=gtk_tree_view_column_get_sort_order(col); }
    at++; if (!first) add(s,","); first=0;
    if (it) quote(s,t);
    else { add(s,"{\"name\":"); quote(s,gtk_tree_view_column_get_title(col)); word(s,"kind",k); flag(s,"edit",editable); add(s,"}"); }
    g_free(t); g_list_free(cells);
  }
  g_list_free(all);
  if (first) {
    if (it) { C *v=cellText(m,it,firstText(m)); quote(s,v); g_free(v); }
    else add(s,"{\"name\":\"\",\"kind\":\"text\"}");
  }
  add(s,"]");
  if (sorted>=0) fmt(s,",\"n\":%d,\"v\":%s",sorted,down?"false":"true");
  if (it && check>=0) fmt(s,",\"check\":%s",check?"true":"false");
  if (it && progress>=0) number(s,"v",progress/100.);
}
static void fileIcon(String *s,P m,P it) {
  P icon=0; gtk_tree_model_get(m,it,0,&icon,-1);
  if (is(icon,"GThemedIcon")) { Str *names=g_themed_icon_get_names(icon); if (names) word(s,"icon",*names); }
  if (icon) g_object_unref(icon);
}
static I visibleRows(Part *p,P m,P parent,I depth,I at,String *s,P chosen) {
  P w=p->w; I tree=is(w,"GtkTreeView"), flat=!tree || (gtk_tree_model_get_flags(m)&2);
  I count=gtk_tree_model_iter_n_children(m,parent), start=flat?p->from:0;
  if (flat && !s) return count;
  for (I i=start;i<count && depth<64;i++) {
    I n=flat?i:at++;
    if (flat && n>=p->from+p->amount) break;
    Iter it; if (!gtk_tree_model_iter_nth_child(m,&it,parent,i)) break;
    P path=gtk_tree_model_get_path(m,&it); I kids=!flat && gtk_tree_model_iter_has_child(m,&it), open=kids && gtk_tree_view_row_expanded(w,path);
    if (s && n>=p->from && n<p->from+p->amount) {
      C *key=gtk_tree_path_to_string(path); if (n!=p->from) add(s,",");
      fmt(s,"{\"k\":\"%s\",\"deep\":%d",key,depth); g_free(key);
      columns(s,w,m,&it); flag(s,"kids",kids); flag(s,"open",open);
      I on=tree?gtk_tree_selection_path_is_selected(gtk_tree_view_get_selection(w),path):is(w,"GtkIconView")?gtk_icon_view_path_is_selected(w,path):0;
      if (is(m,"FmFolderModel")) {
        fileIcon(s,m,&it);
        if (chosen) {
          P info=0; gtk_tree_model_get(m,&it,8,&info,-1);
          for (List *l=((List **)chosen)[1];l;l=l->next) if (l->data==info) { on=1; break; }
        }
      }
      fmt(s,",\"on\":%s}",on?"true":"false");
    }
    if (open) at=visibleRows(p,m,&it,depth+1,at,s,chosen);
    gtk_tree_path_free(path);
  }
  return flat?count:at;
}
static void table(Part *p,String *s) {
  P w=p->w,m=model(w); I mode=0;
  if (m) {
    watch(p->owner,m,0);
    if (is(w,"GtkTreeView")) {
      P sel=gtk_tree_view_get_selection(w); watch(p->owner,sel,0); mode=gtk_tree_selection_get_mode(sel);
      flag(s,"tree",!(gtk_tree_model_get_flags(m)&2));
    } else if (is(w,"GtkIconView")) mode=gtk_icon_view_get_selection_mode(w);
    else { I (*get)(P)=symbol("fm_folder_view_get_selection_mode"); P view=folder(w); if (view && get) mode=get(view); }
    p->total=visibleRows(p,m,0,0,0,0,0); columns(s,w,m,0); g_object_unref(m);
  } else if (is(w,"GtkListBox") || is(w,"GtkFlowBox")) {
    List *all=gtk_container_get_children(w); p->total=0;
    for (List *l=all;l;l=l->next) p->total++;
    g_list_free(all); g_object_get(w,"selection-mode",&mode,(P)0);
  } else p->total=0;
  fmt(s,",\"total\":%d",p->total); flag(s,"many",mode==3);
}
extern I gtk_list_box_row_is_selected(P), gtk_flow_box_child_is_selected(P);
extern void gtk_list_box_select_row(P,P), gtk_flow_box_select_child(P,P), gtk_list_box_unselect_all(P), gtk_flow_box_unselect_all(P);
static void rows(Part *p,I force) {
  P w=p->w, m=model(w); String *s=str(0);
  fmt(s,"{\"t\":\"rows\",\"id\":\"%s\",\"from\":%d,\"total\":%d,\"rows\":[",p->id,p->from,p->total);
  if (m) {
    P view=folder(w), selected=0;
    P (*chosen)(P)=symbol("fm_folder_view_dup_selected_files"); void (*unref)(P)=symbol("fm_list_unref");
    if (!is(w,"GtkTreeView") && view && chosen && unref) selected=chosen(view);
    visibleRows(p,m,0,0,0,s,selected);
    if (selected) unref(selected); g_object_unref(m);
  } else if (is(w,"GtkListBox") || is(w,"GtkFlowBox")) {
    List *all=gtk_container_get_children(w); I i=0;
    for (List *l=all;l && i<p->from+p->amount;l=l->next,i++) if (i>=p->from) {
      I on=is(w,"GtkListBox")?gtk_list_box_row_is_selected(l->data):gtk_flow_box_child_is_selected(l->data);
      if (i!=p->from) add(s,","); fmt(s,"{\"k\":\"%d\",\"on\":%s,\"c\":[",i,on?"true":"false"); quote(s,caption(l->data)); add(s,"]}");
    }
    g_list_free(all);
  }
  add(s,"]}"); U hash=g_str_hash(s->s);
  if (force || p->rows!=hash) { p->rows=hash; emit(s); } else release(s);
}

static void popup(P w,P path) {
  I handled=0; gtk_widget_grab_focus(w); g_signal_emit_by_name(w,"popup-menu",&handled);
  if (handled) return;
  P view=folder(w); void (*click)(P,P,I)=symbol("fm_folder_view_item_clicked");
  if (view && click) { click(view,path,3); return; }
  P g=gtk_widget_get_window(w); Box r={0,0,2,2};
  if (path && is(w,"GtkTreeView")) { g=gtk_tree_view_get_bin_window(w); gtk_tree_view_get_cell_area(w,path,0,&r); }
  if (path && is(w,"GtkIconView")) gtk_icon_view_get_cell_rect(w,path,0,&r);
  if (!g) return;
  struct Button { I type; P window; I synthetic; U time; D x,y; P axes; U state,button; P device; D rootX,rootY; } *e=gdk_event_new(4);
  I x,y; gdk_window_get_origin(g,&x,&y);
  e->window=g_object_ref(g); e->synthetic=1; e->button=3; e->x=r.x+r.w/2; e->y=r.y+r.h/2; e->rootX=x+e->x; e->rootY=y+e->y;
  gdk_event_set_device(e,gdk_seat_get_pointer(gdk_display_get_default_seat(gdk_display_get_default())));
  gtk_widget_event(w,e); gdk_event_free(e);
}
// The host only knows the columns one can see, so its numbers count those.
static P column(P w,I n) {
  List *all=gtk_tree_view_get_columns(w); P found=0;
  for (List *l=all;l;l=l->next) if (gtk_tree_view_column_get_visible(l->data) && n--==0) { found=l->data; break; }
  g_list_free(all); return found;
}
static void row(P w,C **f) {
  Str key=f[10], act=f[11]; I pick=eq(act,"select") || eq(act,"add") || eq(act,"menu"), clear=!eq(act,"add");
  for (Str t=key;*t;t++) if ((*t<'0' || *t>'9') && *t!=':') { done(f[1],"Invalid row."); return; }
  if (!*key || strlen(key)>256) { done(f[1],"Invalid row."); return; }
  if (eq(act,"sort")) {
    P col=is(w,"GtkTreeView")?column(w,atoi(f[12])):0; I can=col && gtk_tree_view_column_get_clickable(col);
    done(f[1],can?0:"This list cannot be sorted by that column."); if (can) gtk_tree_view_column_clicked(col); return;
  }
  if (is(w,"GtkListBox") || is(w,"GtkFlowBox")) {
    List *all=gtk_container_get_children(w), *l=all; I i=atoi(key), list=is(w,"GtkListBox"); while (l && i-->0) l=l->next;
    P child=l?g_object_ref(l->data):0; g_list_free(all);
    if (!child) { done(f[1],"That row is gone."); return; }
    done(f[1],0);
    if (pick && list) { if (clear) gtk_list_box_unselect_all(w); gtk_list_box_select_row(w,child); }
    if (pick && !list) { if (clear) gtk_flow_box_unselect_all(w); gtk_flow_box_select_child(w,child); }
    if (eq(act,"open")) g_signal_emit_by_name(w,list?"row-activated":"child-activated",child);
    if (eq(act,"menu")) popup(child,0);
    g_object_unref(child); return;
  }
  P m=model(w), path=gtk_tree_path_new_from_string(key); Iter it;
  if (!m || !path || !gtk_tree_model_get_iter(m,&it,path)) done(f[1],"That row is gone.");
  else if (is(w,"GtkTreeView")) {
    P sel=gtk_tree_view_get_selection(w), col=column(w,atoi(f[12]));
    if (eq(act,"edit") || eq(act,"check")) {
      List *all=col?gtk_cell_layout_get_cells(col):0; P found=0;
      if (col) gtk_tree_view_column_cell_set_cell_data(col,m,&it,0,0);
      for (List *l=all;l;l=l->next) {
        I enabled=0; I edit=eq(act,"edit");
        if (is(l->data,edit?"GtkCellRendererText":"GtkCellRendererToggle")) g_object_get(l->data,edit?"editable":"activatable",&enabled,(P)0);
        if (enabled) found=l->data;
      }
      g_list_free(all); done(f[1],found?0:"This column cannot be edited.");
      if (found) { if (eq(act,"edit")) g_signal_emit_by_name(found,"edited",key,f[4]); else g_signal_emit_by_name(found,"toggled",key); }
    } else {
      done(f[1],0);
      if (pick) { if (clear) gtk_tree_selection_unselect_all(sel); gtk_tree_selection_select_path(sel,path); }
      if (eq(act,"open")) gtk_tree_view_row_activated(w,path,col);
      if (eq(act,"expand")) gtk_tree_view_expand_row(w,path,0);
      if (eq(act,"fold")) gtk_tree_view_collapse_row(w,path);
      if (eq(act,"menu")) popup(w,path);
    }
  } else if (is(w,"GtkIconView")) {
    done(f[1],0);
    if (pick) { if (clear) gtk_icon_view_unselect_all(w); gtk_icon_view_select_path(w,path); }
    if (eq(act,"open")) gtk_icon_view_item_activated(w,path);
    if (eq(act,"menu")) popup(w,path);
  } else {
    P view=folder(w),info=0; void (*unselect)(P)=symbol("fm_folder_view_unselect_all"), (*select)(P,P)=symbol("fm_folder_view_select_file_path"), (*click)(P,P,I)=symbol("fm_folder_view_item_clicked");
    P (*get)(P)=symbol("fm_file_info_get_path");
    if (is(m,"FmFolderModel")) gtk_tree_model_get(m,&it,8,&info,-1);
    if (view && info && get && select && unselect && click) {
      done(f[1],0);
      if (pick) { if (clear) unselect(view); select(view,get(info)); }
      if (eq(act,"open")) click(view,path,1);
      if (eq(act,"menu")) popup(w,path);
    } else done(f[1],"This view cannot select files.");
  }
  if (m) g_object_unref(m); if (path) gtk_tree_path_free(path);
}
static void value(P w,C **f) {
  Str v=f[4]; I on=atoi(v)!=0;
  if (is(w,"GtkSpinButton")) gtk_spin_button_set_value(w,g_ascii_strtod(v,0));
  else if (is(w,"GtkRange")) gtk_range_set_value(w,g_ascii_strtod(v,0));
  else if (is(w,"FmPathEntry") && *v=='/') {
    P (*path)(Str)=symbol("fm_path_new_for_str"); void (*set)(P,P)=symbol("fm_path_entry_set_path"), (*unref)(P)=symbol("fm_path_unref");
    P file=path && set && unref?path(v):0;
    if (file) { set(w,file); unref(file); } else gtk_entry_set_text(w,v);
  }
  else if (is(w,"GtkEntry") && gtk_editable_get_editable(w)) gtk_entry_set_text(w,v);
  else if (is(w,"GtkSwitch")) gtk_switch_set_active(w,on);
  else if (is(w,"GtkToggleButton")) gtk_toggle_button_set_active(w,on);
  else if (is(w,"GtkCheckMenuItem")) gtk_check_menu_item_set_active(w,on);
  else if (is(w,"GtkExpander")) gtk_expander_set_expanded(w,on);
  else if (is(w,"GtkFontChooser")) gtk_font_chooser_set_font(w,v);
  else if (is(w,"GtkFileChooser")) {
    if (*v && gtk_file_chooser_get_action(w)==1) {
      extern C *g_path_get_basename(Str), *g_path_get_dirname(Str);
      C *dir=g_path_get_dirname(v), *name=g_path_get_basename(v);
      if (*v=='/') gtk_file_chooser_set_current_folder(w,dir);
      gtk_file_chooser_set_current_name(w,name); g_free(dir); g_free(name);
    } else {
      gtk_file_chooser_unselect_all(w);
      if (*v) gtk_file_chooser_select_filename(w,v);
      for (I i=16;f[i];i++) gtk_file_chooser_select_filename(w,f[i]);
    }
  } else if (is(w,"GtkCalendar")) {
    U y,m,d; if (sscanf(v,"%u-%u-%u",&y,&m,&d)!=3 || !m || m>12 || !d || d>31) { done(f[1],"Invalid date."); return; }
    gtk_calendar_select_month(w,m-1,y); gtk_calendar_select_day(w,d);
  } else if (is(w,"GtkColorChooser")) {
    U r,g,b,a=255; if (sscanf(v,"#%2x%2x%2x%2x",&r,&g,&b,&a)<3) { done(f[1],"Invalid color."); return; }
    Color c={r/255.,g/255.,b/255.,a/255.}; gtk_color_chooser_set_rgba(w,&c);
  } else { done(f[1],"This control cannot change its value."); return; }
  done(f[1],0);
}
static void sendIcon(C **f) {
  I size=atoi(f[15]); P pix=gtk_icon_theme_load_icon(gtk_icon_theme_get_default(),f[14],size>0 && size<=512?size:48,16,0);
  C *buf=0; U len;
  if (pix && gdk_pixbuf_save_to_buffer(pix,&buf,&len,"png",0,(P)0)) {
    String *s=str("{\"t\":\"icon\""); C *data=g_base64_encode(buf,len);
    word(s,"name",f[14]); word(s,"png",data); add(s,"}"); emit(s); g_free(data); g_free(buf); done(f[1],0);
  } else done(f[1],"The icon was not found.");
  if (pix) g_object_unref(pix);
}
static void action(Part *p,P w,C **f) {
  Str op=f[0],n=f[1]; Window *d=p->owner;
  if (eq(op,"rows")) {
    I start=atoi(f[6]), count=atoi(f[9]); if (start<0 || start>100000000 || count<0) { done(n,"Invalid range."); return; }
    p->from=start; p->amount=count>1024?1024:count; rows(p,1); done(n,0); return;
  }
  if (eq(op,"fill")) {
    P m=is(w,"GtkMenuItem")?gtk_menu_item_get_submenu(w):w;
    if (!is(m,"GtkMenu")) { done(n,"That part has no submenu."); return; }
    d->fill=identity(m); changed(p); done(n,0); g_signal_emit_by_name(m,"show"); return;
  }
  if (eq(op,"close")) { done(n,0); if (is(w,"GtkMenu")) gtk_menu_popdown(w); else if (d->popup) gtk_menu_popdown(d->popup); return; }
  if (!gtk_widget_is_sensitive(w)) { done(n,"This control is disabled."); return; }
  if (eq(op,"text") || eq(op,"mark")) { edit(p,f,eq(op,"mark")); return; }
  changed(p);
  if (eq(op,"value")) { value(w,f); return; }
  if (eq(op,"row")) { row(w,f); return; }
  if (eq(op,"pick")) {
    I i=atoi(n); done(n,0);
    if (is(w,"GtkComboBox")) gtk_combo_box_set_active(w,i);
    else if (is(w,"GtkNotebook")) gtk_notebook_set_current_page(w,i);
    else {
      if (is(w,"GtkStackSwitcher")) w=gtk_stack_switcher_get_stack(w);
      if (is(w,"GtkStack")) { List *all=gtk_container_get_children(w), *l=all; while (l && i-->0) l=l->next; if (l) gtk_stack_set_visible_child(w,l->data); g_list_free(all); }
    }
    return;
  }
  if (eq(op,"focus")) { done(n,0); gtk_widget_grab_focus(w); return; }
  if (eq(op,"menu")) { done(n,0); popup(w,0); return; }
  if (!eq(op,"press")) { done(n,"Unknown command."); return; }
  done(n,0);
  if (is(w,"GtkMenuItem")) {
    P menu=d->popup && (p->menu || gtk_widget_get_parent(w)==d->popup)?g_object_ref(d->popup):0;
    gtk_menu_item_activate(w);
    if (menu) { if (gtk_widget_get_mapped(menu)) gtk_menu_popdown(menu); g_object_unref(menu); }
  } else if (is(w,"GtkButton")) gtk_button_clicked(w);
  else if (is(w,"GtkToolButton")) g_signal_emit_by_name(w,"clicked");
  else gtk_widget_activate(w);
}
// The widget visibility check normally disables accelerators of hidden
// menubars. Preserve sensitivity and only relax visibility while bare.
static I canActivate(P w,U signal,P data) { return gtk_widget_is_sensitive(w); }
static void bare(Part *p) {
  I bits=p->owner->bare;
  if (eq(p->kind,"item") && !p->menu) {
    if ((bits&1) && !p->accel) p->accel=g_signal_connect_data(p->w,"can-activate-accel",canActivate,0,0,0);
    if (!(bits&1) && p->accel) { g_signal_handler_disconnect(p->w,p->accel); p->accel=0; }
    return;
  }
  I hide=bits & (eq(p->kind,"menubar")?1:eq(p->kind,"toolbar")?2:eq(p->kind,"status")?4:0);
  if (hide && gtk_widget_get_visible(p->w)) { p->bare=1; gtk_widget_hide(p->w); }
  else if (!hide && p->bare) { p->bare=0; gtk_widget_show(p->w); }
}
static void command(C **f) {
  Str op=f[0],n=f[1]; U xid=atoi(f[2]);
  if (eq(op,"icon")) { sendIcon(f); return; }
  if (eq(op,"open")) {
    Window *d=openWindow(xid);
    if (d && d->top) { snapshot(d,1); done(n,0); } else done(n,"The window has closed.");
    return;
  }
  if (eq(op,"leave")) { Window *d=window(xid); if (d) leave(d); done(n,0); return; }
  if (eq(op,"bare")) {
    Window *d=window(xid); if (!d) { done(n,"Open the window first."); return; }
    d->bare=0;
    if (atoi(f[13])) for (I i=16;f[i];i++) d->bare |= eq(f[i],"menubar")?1:eq(f[i],"toolbar")?2:eq(f[i],"statusbar")?4:0;
    for (Part *p=d->parts;p;p=p->next) if (p->w && p->kind) bare(p);
    done(n,0); return;
  }
  for (Window *d=windows;d;d=d->next) if (!xid || xid==d->xid)
    for (Part *p=d->parts;p;p=p->next) if (p->w && *p->id && eq(p->id,f[3]) && !gtk_widget_in_destruction(p->w)) {
      P w=g_object_ref(p->w); action(p,w,f); g_object_unref(w); return;
    }
  done(n,"That control is gone.");
}
