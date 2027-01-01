/* A GTK module: what the programs in Dot OS cannot be told in a style sheet or a setting.
   Folders wear the look a person gave them (.directory), and Space shows the chosen file, in every program that uses libfm.
   Built without headers for the guest; everything of libfm is looked up by name, so other programs load it all the same. */
typedef void *P; typedef int I; typedef unsigned U; typedef unsigned long L; typedef char C;
typedef struct S { P data; struct S *next; } S;
typedef struct { L type; long long a, b; } V; /* GValue */
typedef struct { U id; I run; } Hint;
extern P g_module_open(const C *, I); extern I g_module_symbol(P, const C *, P *); extern L g_type_from_name(const C *); extern P g_type_class_ref(L);
extern U g_signal_lookup(const C *, L); extern L g_signal_add_emission_hook(U, U, I (*)(Hint *, U, const V *, P), P, P);
extern P g_value_get_object(const V *); extern P g_value_get_pointer(const V *); extern P g_value_get_boxed(const V *); extern L gtk_widget_get_type(void); extern P gtk_widget_get_parent(P); extern L g_type_is_a(L, L);
extern C *g_build_filename(const C *, ...); extern I g_file_test(const C *, I); extern P g_key_file_new(void); extern I g_key_file_load_from_file(P, const C *, I, P); extern C *g_key_file_get_string(P, const C *, const C *, P); extern void g_key_file_free(P);
extern void g_free(P); extern P g_icon_new_for_string(const C *, P); extern void g_object_unref(P); extern I g_spawn_async(const C *, C **, C **, I, P, P, P, P);

static I (*is_dir)(P); static P (*get_path)(P); static C *(*path_str)(P); static void (*set_icon)(P, P); static P (*chosen)(P); static L (*view_type)(void); static void (*done)(P);
static I ready;
static P self;
static I find(const C *n, P f) { return g_module_symbol(self, n, f); }
static void dress(P info) {
  if (!info || !is_dir(info)) return;
  C *path = path_str(get_path(info)); if (!path) return;
  C *file = g_build_filename(path, ".directory", (P)0);
  if (path[0] == '/' && g_file_test(file, 1)) {
    P k = g_key_file_new();
    if (g_key_file_load_from_file(k, file, 0, 0)) { C *name = g_key_file_get_string(k, "Desktop Entry", "Icon", 0); if (name && name[0]) { P icon = g_icon_new_for_string(name, 0); if (icon) { set_icon(info, icon); g_object_unref(icon); } } g_free(name); }
    g_key_file_free(k);
  }
  g_free(file); g_free(path);
}
/* This kernel tells nobody about changed files, so the folders that are shown are looked at every other second. Only one whose
   own time has changed is read again. */
extern void g_object_weak_ref(P, void (*)(P, P), P); extern U g_timeout_add_seconds(U, I (*)(P), P); extern P g_file_new_for_path(const C *); extern P g_file_query_info(P, const C *, I, P, P); extern unsigned long long g_file_info_get_attribute_uint64(P, const C *); extern U g_file_info_get_attribute_uint32(P, const C *);
static P (*where)(P); static void (*reload)(P);
static struct { P folder; unsigned long long at; } seen[16];
static void gone(P x, P folder) { for (I i = 0; i < 16; i++) if (seen[i].folder == folder) seen[i].folder = 0; }
static unsigned long long moment(P folder) {
  C *path = path_str(where(folder)); unsigned long long at = 0;
  if (path && path[0] == '/') { P f = g_file_new_for_path(path), i = g_file_query_info(f, "time::modified,time::modified-usec", 0, 0, 0); if (i) { at = g_file_info_get_attribute_uint64(i, "time::modified") * 1000000 + g_file_info_get_attribute_uint32(i, "time::modified-usec"); g_object_unref(i); } g_object_unref(f); }
  g_free(path); return at;
}
static I look(P x) { for (I i = 0; i < 16; i++) if (seen[i].folder) { P one = seen[i].folder; unsigned long long at = moment(one); if (at && at != seen[i].at) { seen[i].at = at; reload(one); } } return 1; }
static void watch(P folder) {
  I free = -1; for (I i = 0; i < 16; i++) { if (seen[i].folder == folder) return; if (!seen[i].folder) free = i; }
  if (free < 0 || !where || !reload) return; seen[free].folder = folder; seen[free].at = moment(folder); g_object_weak_ref(folder, gone, 0);
}
/* Comes before anybody who shows the folder hears of its files. */
static I came(Hint *h, U n, const V *v, P x) { if (n) watch(g_value_get_object(v)); if (n > 1) for (S *l = g_value_get_pointer(v + 1); l; l = l->next) dress(l->data); return 1; }
static I key(Hint *h, U n, const V *v, P x) {
  const U *e = n > 1 ? g_value_get_boxed(v + 1) : 0; P w = g_value_get_object(v);
  /* GdkEventKey on 32 bits: type, window, send_event, time, state, keyval. Space alone, once for each press. */
  if (!e || !w || e[5] != 0x20 || (e[4] & 0x4000000d)) return 1;
  L view = view_type();
  for (P p = w; p; p = gtk_widget_get_parent(p)) if (g_type_is_a(**(L **)p, view)) {
    P list = chosen(p); if (!list) return 1;
    P *link = ((P **)list)[1]; /* FmList: its functions, then a GQueue whose first field is the first link */ C *path = link ? path_str(*link) : 0; done(list);
    if (path && path[0] == '/') { C *words[] = {"dot-shell", "look", path, 0}; g_spawn_async(0, words, 0, 4 | 8 | 16, 0, 0, 0, 0); }
    g_free(path); return 1;
  }
  return 1;
}
/* Text does not begin at the very edge of its window. */
extern L gtk_text_view_get_type(void); extern I gtk_text_view_get_left_margin(P); extern void gtk_text_view_set_left_margin(P, I); extern void gtk_text_view_set_right_margin(P, I); extern void gtk_text_view_set_top_margin(P, I); extern void gtk_text_view_set_bottom_margin(P, I);
extern const C *g_type_name(L); extern I g_strcmp0(const C *, const C *); extern void g_list_free(P);
extern L gtk_image_get_type(void); extern void g_object_get(P, const C *, ...); extern P gtk_icon_theme_get_default(void); extern I gtk_icon_theme_has_icon(P, const C *); extern void gtk_image_set_from_icon_name(P, const C *, I); extern C *g_strconcat(const C *, ...); extern I g_str_has_suffix(const C *, const C *); extern I g_str_has_prefix(const C *, const C *);
/* Asked for an old name, GTK answers with tiny pictures from its own library, twenty years old. The signs of the theme go in their place. */
static void sign(P w) {
  static const C *old[] = {"gtk-go-back", "go-previous", "gtk-go-forward", "go-next", "gtk-home", "go-home", "gtk-new", "tab-new", "gtk-open", "document-open", "gtk-save", "document-save", "gtk-add", "list-add", "gtk-remove", "list-remove", "gtk-refresh", "view-refresh", "gtk-find", "edit-find", "gtk-close", "window-close", "gtk-jump-to", "go-jump", "gtk-preferences", "preferences-system", "gtk-properties", "document-properties", "gtk-cancel", "process-stop", "gtk-stop", "process-stop", 0};
  C *name = 0, *stock = 0, *full; I size = 0; g_object_get(w, "icon-name", &name, "stock", &stock, "icon-size", &size, (P)0);
  const C *use = name ? name : stock;
  if (use && size > 0 && size < 6 && !g_str_has_suffix(use, "-symbolic")) {
    for (I i = 0; old[i]; i += 2) if (!g_strcmp0(use, old[i])) { use = old[i + 1]; break; }
    if (g_str_has_prefix(use, "gtk-")) use += 4;
    full = g_strconcat(use, "-symbolic", (P)0); if (gtk_icon_theme_has_icon(gtk_icon_theme_get_default(), full)) gtk_image_set_from_icon_name(w, full, size); g_free(full);
  }
  g_free(name); g_free(stock);
}
extern L gtk_notebook_get_type(void); extern L gtk_box_get_type(void); extern void gtk_container_child_set(P, P, const C *, ...);
/* The names below the pictures. The one who draws them measures less than it draws, which cuts the lower ends of letters off, and marks
   a chosen one with a hard block. So both are done here, with the colours and corners of the style sheet. */
typedef struct { I x, y, w, h; } Box;
extern void g_object_get(P, const C *, ...); extern P gtk_widget_create_pango_layout(P, const C *); extern void pango_layout_set_width(P, I); extern void pango_layout_set_height(P, I); extern void pango_layout_set_wrap(P, I); extern void pango_layout_set_alignment(P, I); extern void pango_layout_set_ellipsize(P, I); extern void pango_layout_get_pixel_extents(P, Box *, Box *);
extern P gtk_widget_get_style_context(P); extern void gtk_style_context_save(P); extern void gtk_style_context_add_class(P, const C *); extern void gtk_style_context_restore(P); extern U gtk_style_context_get_state(P); extern void gtk_style_context_set_state(P, U); extern void gtk_render_background(P, P, double, double, double, double); extern void gtk_render_layout(P, P, double, double, P);
static void (*old_draw)(P, P, P, const Box *, const Box *, U); static void (*old_high)(P, P, I *, I *); static void (*old_high_for)(P, P, I, I *, I *);
static P words(P cell, P w) {
  C *text = 0; I wide = -1, high = -1; g_object_get(cell, "text", &text, "wrap-width", &wide, "max-height", &high, (P)0);
  if (wide <= 0 || !text) { g_free(text); return 0; }
  P l = gtk_widget_create_pango_layout(w, text); g_free(text);
  pango_layout_set_width(l, wide * 1024); pango_layout_set_wrap(l, 2); pango_layout_set_alignment(l, 1); if (high > 0) { pango_layout_set_height(l, high * 1024); pango_layout_set_ellipsize(l, 3); }
  return l;
}
static I tall(P cell, P w) { P l = words(cell, w); if (!l) return 0; Box ink, all; pango_layout_get_pixel_extents(l, &ink, &all); g_object_unref(l); I low = ink.y + ink.h; return (low > all.h ? low : all.h) + 6; }
static void high(P cell, P w, I *a, I *b) { I h = tall(cell, w); if (!h) { old_high(cell, w, a, b); return; } if (a) *a = h; if (b) *b = h; }
static void high_for(P cell, P w, I wide, I *a, I *b) { I h = tall(cell, w); if (!h) { old_high_for(cell, w, wide, a, b); return; } if (a) *a = h; if (b) *b = h; }
static void draw(P cell, P cr, P w, const Box *back, const Box *at, U flags) {
  P l = words(cell, w); if (!l) { old_draw(cell, cr, w, back, at, flags); return; }
  I wide = 0; g_object_get(cell, "wrap-width", &wide, (P)0); Box ink, all; pango_layout_get_pixel_extents(l, &ink, &all);
  double x = at->x + (at->w - wide) / 2, y = at->y + 3; P c = gtk_widget_get_style_context(w); gtk_style_context_save(c);
  U state = gtk_style_context_get_state(c) & ~4u; if (flags & 1) state |= 4; gtk_style_context_add_class(c, "view"); gtk_style_context_set_state(c, state);
  if (flags & 1) { double more = 7; if (all.w + more * 2 > at->w) more = (at->w - all.w) / 2.0; gtk_render_background(c, cr, x + all.x - more, y - 3, all.w + more * 2, all.h + 6); }
  gtk_render_layout(c, cr, x, y, l); gtk_style_context_restore(c); g_object_unref(l);
}
/* The class of every renderer: GObject takes 17 words, then come the eight functions we know. */
static void names(void) {
  L (*type)(void) = 0; if (!find("fm_cell_renderer_text_get_type", &type)) return; P *c = g_type_class_ref(type()); if (!c || c[17 + 7] == (P)draw) return;
  old_high_for = c[17 + 2]; old_high = c[17 + 3]; old_draw = c[17 + 7]; c[17 + 2] = high_for; c[17 + 3] = high; c[17 + 7] = draw;
}
static I shown(Hint *h, U n, const V *v, P x) {
  P w = g_value_get_object(v);
  if (w && g_type_is_a(**(L **)w, gtk_image_get_type())) sign(w);
  if (w && g_type_is_a(**(L **)w, gtk_text_view_get_type()) && gtk_text_view_get_left_margin(w) < 12) { gtk_text_view_set_left_margin(w, 12); gtk_text_view_set_right_margin(w, 12); gtk_text_view_set_top_margin(w, 8); gtk_text_view_set_bottom_margin(w, 12); }
  /* Some programs pack their pages with a gap around them, which shows as a line of another colour. */
  if (w && g_type_is_a(**(L **)w, gtk_notebook_get_type())) { P box = gtk_widget_get_parent(w); if (box && g_type_is_a(**(L **)box, gtk_box_get_type())) gtk_container_child_set(box, w, "padding", 0, (P)0); }
  return 1;
}
static void listen(void) {
  if (ready) return;
  L folder = g_type_from_name("FmFolder"); if (!folder) return;
  ready = 1; g_type_class_ref(folder); U s = g_signal_lookup("files-added", folder); if (s) g_signal_add_emission_hook(s, 0, came, 0, 0);
  s = g_signal_lookup("files-changed", folder); if (s) g_signal_add_emission_hook(s, 0, came, 0, 0);
  if (find("fm_folder_get_path", &where) && find("fm_folder_reload", &reload)) g_timeout_add_seconds(2, look, 0);
  if (view_type && chosen && done) { s = g_signal_lookup("key-press-event", gtk_widget_get_type()); if (s) g_signal_add_emission_hook(s, 0, key, 0, 0); }
}
__attribute__((visibility("default"))) void gtk_module_init(I *argc, C ***argv) {
  extern void parts_begin(void); parts_begin();
  P kind = g_type_class_ref(gtk_widget_get_type()); U s = kind ? g_signal_lookup("map", gtk_widget_get_type()) : 0; if (s) g_signal_add_emission_hook(s, 0, shown, 0, 0);
  self = g_module_open(0, 1); if (!self) return; names();
  if (!find("fm_file_info_is_dir", &is_dir) || !find("fm_file_info_get_path", &get_path) || !find("fm_path_to_str", &path_str) || !find("fm_file_info_set_icon", &set_icon)) return;
  find("fm_folder_view_dup_selected_file_paths", &chosen); find("fm_folder_view_get_type", &view_type); find("fm_list_unref", &done);
  P type = 0; if (find("fm_folder_get_type", &type)) ((L (*)(void))type)();
  listen();
}
