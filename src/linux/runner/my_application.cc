#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <cairo.h>
#include <gdk/gdkx.h>
#include <pango/pangocairo.h>
#ifdef HAVE_AYATANA_APPINDICATOR
#include <libayatana-appindicator/app-indicator.h>
#endif

#include <glib/gstdio.h>
#include <string.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  FlMethodChannel* channel;
  gboolean close_to_tray;
  gboolean tray_active;
  gboolean allow_close;
  gboolean main_visible;
  gchar* tip;
  GtkWidget* tray_menu;
  GtkWidget* tray_open_item;
#ifdef HAVE_AYATANA_APPINDICATOR
  AppIndicator* indicator;
#endif
  GtkStatusIcon* status_icon;

  // 悬浮歌词（独立置顶透明 GTK 窗，纯 Cairo/Pango 绘制，逐字卡拉 OK）
  GtkWindow* float_window;
  GtkWidget* float_area;
  gboolean float_alive;
  gboolean float_composited;
  gboolean float_stopping;
  gchar* float_main;
  gchar* float_sub;
  double float_progress;
  gboolean float_word_timing;
  int float_cfg_font_size;
  int float_cfg_opacity;
  int float_cfg_show_sub;
  int float_cfg_on_top;
  int float_cfg_style;
  int float_cfg_weight;
  int float_cfg_locked;
  guint32 float_col_base;
  guint32 float_col_hi;
  guint32 float_col_sub;
  int float_req_w;
  int float_req_h;
  int float_cur_h;
  gboolean float_dragging;
  int float_drag_off_x;
  int float_drag_off_y;

  // MPRIS 媒体会话（org.mpris.MediaPlayer2.music）
  GDBusConnection* mpris_conn;
  guint mpris_reg_root_id;
  guint mpris_reg_player_id;
  guint mpris_track_seq;
  gchar* mpris_track_id;
  gchar* mpris_title;
  gchar* mpris_artist;
  gchar* mpris_album;
  gchar* mpris_art_url;
  gchar* mpris_art_path;
  int mpris_duration_ms;
  int mpris_pos_ms;
  gint64 mpris_pos_at_us;
  int mpris_status;  // 1=Playing 0=Paused -1=Stopped
  gboolean mpris_playing;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static void float_stop(MyApplication* self, gboolean notify_dart);
static void media_shutdown(MyApplication* self);

// 托盘图标：直接用应用图标（与窗口内 LOGO 同一张 app_icon.png）。
static gchar* app_icon_file_path() {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  if (exe == nullptr) return nullptr;
  g_autofree gchar* dir = g_path_get_dirname(exe);
  gchar* path = g_build_filename(dir, "data", "flutter_assets", "assets",
                                 "app_icon.png", nullptr);
  if (g_file_test(path, G_FILE_TEST_EXISTS)) return path;
  g_free(path);
  return nullptr;
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// ---------------------------------------------------------------- Dart 通道

static void notify_visibility(MyApplication* self) {
  if (self->channel == nullptr) return;
  FlValue* args = fl_value_new_bool(self->main_visible);
  fl_method_channel_invoke_method(self->channel, "visibility", args, nullptr,
                                  nullptr, nullptr);
  fl_value_unref(args);
}

static void send_action(MyApplication* self, int code) {
  if (self->channel == nullptr) return;
  FlValue* args = fl_value_new_int(code);
  fl_method_channel_invoke_method(self->channel, "trayAction", args, nullptr,
                                  nullptr, nullptr);
  fl_value_unref(args);
}

static void show_main(MyApplication* self) {
  if (self->window == nullptr) return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_present(self->window);
  if (!self->main_visible) {
    self->main_visible = TRUE;
    notify_visibility(self);
  }
}

static void on_status_icon_activate(GtkStatusIcon* icon, gpointer user_data);
static void on_status_icon_popup(GtkStatusIcon* icon, guint button,
                                 guint activate_time, gpointer user_data);

G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static void status_icon_set_tooltip(GtkStatusIcon* icon, const gchar* text) {
  gtk_status_icon_set_tooltip_text(icon, text);
}

static GtkStatusIcon* status_icon_create(GdkPixbuf* pixbuf) {
  return pixbuf != nullptr
             ? gtk_status_icon_new_from_pixbuf(pixbuf)
             : gtk_status_icon_new_from_icon_name("audio-x-generic");
}

static void status_icon_configure(GtkStatusIcon* icon, MyApplication* self,
                                  const gchar* tip) {
  gtk_status_icon_set_title(icon, "音乐");
  gtk_status_icon_set_tooltip_text(icon, tip);
  g_signal_connect(icon, "activate", G_CALLBACK(on_status_icon_activate),
                   self);
  g_signal_connect(icon, "popup-menu", G_CALLBACK(on_status_icon_popup), self);
  gtk_status_icon_set_visible(icon, TRUE);
}
G_GNUC_END_IGNORE_DEPRECATIONS

static void update_tip(MyApplication* self, const gchar* tip) {
  const gchar* text = (tip != nullptr && *tip != '\0') ? tip : "音乐";
  g_free(self->tip);
  self->tip = g_strdup(text);
#ifdef HAVE_AYATANA_APPINDICATOR
  if (self->indicator != nullptr) app_indicator_set_title(self->indicator, text);
#endif
  if (self->status_icon != nullptr) {
    status_icon_set_tooltip(self->status_icon, text);
  }
}

// ---------------------------------------------------------------- 托盘菜单动作

static void on_tray_open(gpointer user_data) {
  show_main(MY_APPLICATION(user_data));
}

static void on_tray_toggle(gpointer user_data) {
  send_action(MY_APPLICATION(user_data), 1);
}

static void on_tray_prev(gpointer user_data) {
  send_action(MY_APPLICATION(user_data), 5);
}

static void on_tray_next(gpointer user_data) {
  send_action(MY_APPLICATION(user_data), 4);
}

static void on_tray_quit(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->allow_close = TRUE;
  float_stop(self, FALSE);
  if (self->window != nullptr) gtk_widget_destroy(GTK_WIDGET(self->window));
  g_application_quit(G_APPLICATION(self));
}

G_GNUC_BEGIN_IGNORE_DEPRECATIONS
static void on_status_icon_activate(GtkStatusIcon* icon, gpointer user_data) {
  show_main(MY_APPLICATION(user_data));
}

static void on_status_icon_popup(GtkStatusIcon* icon, guint button,
                                 guint activate_time, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (self->tray_menu != nullptr) {
    gtk_menu_popup_at_pointer(GTK_MENU(self->tray_menu), nullptr);
  }
}
G_GNUC_END_IGNORE_DEPRECATIONS

static GtkWidget* add_tray_item(GtkWidget* menu, const gchar* label,
                                GCallback cb, MyApplication* self) {
  GtkWidget* item = gtk_menu_item_new_with_label(label);
  g_signal_connect_swapped(item, "activate", cb, self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), item);
  return item;
}

// 确保托盘已创建：优先 StatusNotifierItem（ayatana-appindicator3），
// 构建时没有该库则退到 GtkStatusIcon（XEmbed 托盘）。
static gboolean ensure_tray(MyApplication* self) {
  if (self->tray_active) return TRUE;

  GtkWidget* menu = gtk_menu_new();
  GtkWidget* open_item =
      add_tray_item(menu, "打开音乐", G_CALLBACK(on_tray_open), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  add_tray_item(menu, "播放 / 暂停", G_CALLBACK(on_tray_toggle), self);
  add_tray_item(menu, "上一首", G_CALLBACK(on_tray_prev), self);
  add_tray_item(menu, "下一首", G_CALLBACK(on_tray_next), self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  add_tray_item(menu, "退出音乐", G_CALLBACK(on_tray_quit), self);
  gtk_widget_show_all(menu);
  self->tray_menu = menu;
  self->tray_open_item = open_item;

  g_autofree gchar* icon_path = app_icon_file_path();
  const gchar* tip = self->tip != nullptr ? self->tip : "音乐";

#ifdef HAVE_AYATANA_APPINDICATOR
  AppIndicator* indicator = app_indicator_new(
      "io.github.ciaotanjiajun.music", "music",
      APP_INDICATOR_CATEGORY_APPLICATION_STATUS);
  if (indicator != nullptr) {
    if (icon_path != nullptr) {
      app_indicator_set_icon_full(indicator, icon_path, "音乐");
    }
    app_indicator_set_title(indicator, tip);
    app_indicator_set_menu(indicator, GTK_MENU(menu));
    app_indicator_set_secondary_activate_target(indicator, open_item);
    app_indicator_set_status(indicator, APP_INDICATOR_STATUS_ACTIVE);
    self->indicator = indicator;
    self->tray_active = TRUE;
    return TRUE;
  }
#endif

  GdkPixbuf* pixbuf =
      icon_path != nullptr ? gdk_pixbuf_new_from_file(icon_path, nullptr)
                           : nullptr;
  GtkStatusIcon* icon = status_icon_create(pixbuf);
  if (pixbuf != nullptr) g_object_unref(pixbuf);
  if (icon == nullptr) return FALSE;
  status_icon_configure(icon, self, tip);
  self->status_icon = icon;
  self->tray_active = TRUE;
  return TRUE;
}

// 关闭按钮：开启「最小化到托盘」且托盘可用时只隐藏窗口，音乐继续播。
static gboolean on_window_delete(GtkWidget* widget, GdkEvent* event,
                                 gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!self->allow_close && self->close_to_tray && self->tray_active) {
    gtk_widget_hide(widget);
    self->main_visible = FALSE;
    notify_visibility(self);
    return TRUE;
  }
  return FALSE;
}


// ---------------------------------------------------------------- 悬浮歌词
//
// 与 Windows 版（Rust Win32 分层窗）对齐的能力：
//   * 透明无底框 + 置顶（onTop）+ 透明度 + 字号/粗细/三档样式（简约单行/双行/大字）
//   * 逐字卡拉 OK：已唱进度用高亮色、未唱用底色（纯色填充，无描边）
//   * 左键按住拖动，松手吸附工作区左缘/中线/右缘；位置回传 Dart 持久化
//   * 锁定位置后输入区域置空 → 鼠标穿透；右键菜单可锁定/关闭
//   * 无合成器（拿不到 RGBA 视觉）时退化为深色圆角底，保证文字可读

static const double kFloatPi = 3.14159265358979323846;

static int float_map_int(FlValue* args, const char* key, int def) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return def;
  FlValue* v = fl_value_lookup_string(args, key);
  if (v == nullptr) return def;
  const FlValueType t = fl_value_get_type(v);
  if (t == FL_VALUE_TYPE_INT) return (int)fl_value_get_int(v);
  if (t == FL_VALUE_TYPE_FLOAT) return (int)fl_value_get_float(v);
  return def;
}

static double float_map_double(FlValue* args, const char* key, double def) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return def;
  FlValue* v = fl_value_lookup_string(args, key);
  if (v == nullptr) return def;
  const FlValueType t = fl_value_get_type(v);
  if (t == FL_VALUE_TYPE_FLOAT) return fl_value_get_float(v);
  if (t == FL_VALUE_TYPE_INT) return (double)fl_value_get_int(v);
  return def;
}

static gboolean float_map_bool(FlValue* args, const char* key, gboolean def) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return def;
  FlValue* v = fl_value_lookup_string(args, key);
  if (v == nullptr || fl_value_get_type(v) != FL_VALUE_TYPE_BOOL) return def;
  return fl_value_get_bool(v) ? TRUE : FALSE;
}

static const gchar* float_map_str(FlValue* args, const char* key) {
  if (args == nullptr || fl_value_get_type(args) != FL_VALUE_TYPE_MAP) return nullptr;
  FlValue* v = fl_value_lookup_string(args, key);
  if (v == nullptr || fl_value_get_type(v) != FL_VALUE_TYPE_STRING) return nullptr;
  return fl_value_get_string(v);
}

static void float_rgb(guint32 col, double* r, double* g, double* b) {
  *r = (double)(col & 0xFF) / 255.0;
  *g = (double)((col >> 8) & 0xFF) / 255.0;
  *b = (double)((col >> 16) & 0xFF) / 255.0;
}

static PangoWeight float_pango_weight(int w) {
  switch (w) {
    case 0: return PANGO_WEIGHT_NORMAL;
    case 1: return PANGO_WEIGHT_MEDIUM;
    case 3: return PANGO_WEIGHT_BOLD;
    case 4: return PANGO_WEIGHT_HEAVY;
    default: return PANGO_WEIGHT_SEMIBOLD;
  }
}

static gboolean float_get_workarea(GdkRectangle* wa) {
  GdkDisplay* display = gdk_display_get_default();
  if (display == nullptr) return FALSE;
  GdkMonitor* mon = nullptr;
  if (gdk_display_get_n_monitors(display) > 0) {
    mon = gdk_display_get_monitor(display, 0);
  }
  if (mon == nullptr) return FALSE;
  gdk_monitor_get_workarea(mon, wa);
  if (wa->width <= 0 || wa->height <= 0) gdk_monitor_get_geometry(mon, wa);
  return wa->width > 0 && wa->height > 0;
}

static void float_send_moved(MyApplication* self, int x, int y) {
  if (self->channel == nullptr) return;
  FlValue* args = fl_value_new_map();
  fl_value_set_string_take(args, "x", fl_value_new_int(x));
  fl_value_set_string_take(args, "y", fl_value_new_int(y));
  fl_method_channel_invoke_method(self->channel, "floatMoved", args, nullptr,
                                  nullptr, nullptr);
  fl_value_unref(args);
}

static void float_draw_line(cairo_t* cr, const gchar* text, double px,
                            int weight, double win_w, double top,
                            double bottom, guint32 color, double alpha,
                            gboolean karaoke, double progress,
                            guint32 hi_color, double hi_alpha) {
  if (text == nullptr || *text == '\0') return;
  const double margin = 18.0;
  double max_w = win_w - margin * 2.0;
  if (max_w < 40.0) max_w = 40.0;
  PangoLayout* layout = pango_cairo_create_layout(cr);
  PangoFontDescription* desc = pango_font_description_new();
  pango_font_description_set_family(desc, "Sans");
  pango_font_description_set_absolute_size(desc, px * PANGO_SCALE);
  pango_font_description_set_weight(desc, float_pango_weight(weight));
  pango_layout_set_font_description(layout, desc);
  pango_layout_set_width(layout, (int)(max_w * PANGO_SCALE));
  pango_layout_set_alignment(layout, PANGO_ALIGN_CENTER);
  pango_layout_set_ellipsize(layout, PANGO_ELLIPSIZE_END);
  pango_layout_set_single_paragraph_mode(layout, TRUE);
  pango_layout_set_text(layout, text, -1);
  PangoRectangle ink;
  PangoRectangle logical;
  pango_layout_get_pixel_extents(layout, &ink, &logical);
  double ty = top + (bottom - top - (double)logical.height) / 2.0;
  if (ty < top) ty = top;
  const double tx = margin;
  double r = 0, g = 0, b = 0;
  float_rgb(color, &r, &g, &b);
  cairo_set_source_rgba(cr, r, g, b, alpha);
  cairo_move_to(cr, tx, ty);
  pango_cairo_show_layout(cr, layout);
  if (karaoke && progress > 0.0 && ink.width > 0) {
    double p = progress > 1.0 ? 1.0 : progress;
    cairo_save(cr);
    cairo_rectangle(cr, tx + ink.x, top, (double)ink.width * p,
                    bottom - top);
    cairo_clip(cr);
    float_rgb(hi_color, &r, &g, &b);
    cairo_set_source_rgba(cr, r, g, b, hi_alpha);
    cairo_move_to(cr, tx, ty);
    pango_cairo_show_layout(cr, layout);
    cairo_restore(cr);
  }
  g_object_unref(layout);
  pango_font_description_free(desc);
}

static gboolean on_float_draw(GtkWidget* widget, cairo_t* cr,
                              gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const int win_w = gtk_widget_get_allocated_width(widget);
  const int win_h = gtk_widget_get_allocated_height(widget);
  if (win_w <= 0 || win_h <= 0) return TRUE;
  cairo_save(cr);
  cairo_set_operator(cr, CAIRO_OPERATOR_CLEAR);
  cairo_paint(cr);
  cairo_restore(cr);
  if (!self->float_composited) {
    const double radius = 14.0;
    cairo_new_sub_path(cr);
    cairo_arc(cr, win_w - radius, radius, radius, -kFloatPi / 2, 0);
    cairo_arc(cr, win_w - radius, win_h - radius, radius, 0, kFloatPi / 2);
    cairo_arc(cr, radius, win_h - radius, radius, kFloatPi / 2, kFloatPi);
    cairo_arc(cr, radius, radius, radius, kFloatPi, 3 * kFloatPi / 2);
    cairo_close_path(cr);
    cairo_set_source_rgba(cr, 26.0 / 255.0, 22.0 / 255.0, 34.0 / 255.0,
                          0.86);
    cairo_fill(cr);
  }
  double alpha = (double)self->float_cfg_opacity / 100.0;
  if (alpha < 0.1) alpha = 0.1;
  const gboolean show_sub =
      self->float_cfg_show_sub != 0 && self->float_cfg_style != 0;
  int base = self->float_cfg_font_size;
  if (base < 12) base = 12;
  const double main_px =
      self->float_cfg_style == 2 ? base * 1.30 : base * 1.15;
  double sub_px = base * 0.62;
  if (sub_px < 11.0) sub_px = 11.0;
  const double card_top = 0.0;
  const double card_bot = (double)win_h;
  double main_top, main_bot, sub_top = 0, sub_bot = 0;
  if (show_sub) {
    main_top = card_top + 6.0;
    main_bot = card_top + (card_bot - card_top) * 0.60;
    sub_top = card_top + (card_bot - card_top) * 0.56;
    sub_bot = card_bot - 6.0;
  } else {
    main_top = card_top + 4.0;
    main_bot = card_bot - 4.0;
  }
  float_draw_line(cr, self->float_main, main_px, self->float_cfg_weight, win_w,
                  main_top, main_bot, self->float_col_base, alpha, TRUE,
                  self->float_word_timing ? self->float_progress : 1.0,
                  self->float_col_hi, alpha);
  if (show_sub) {
    const int sub_weight =
        self->float_cfg_weight > 0 ? self->float_cfg_weight - 1 : 0;
    float_draw_line(cr, self->float_sub, sub_px, sub_weight, win_w, sub_top,
                    sub_bot, self->float_col_sub, alpha, FALSE, 0.0,
                    self->float_col_hi, alpha);
  }
  return TRUE;
}

static void float_apply_input_shape(MyApplication* self) {
  if (self->float_area == nullptr) return;
  GdkWindow* gw = gtk_widget_get_window(self->float_area);
  if (gw == nullptr) return;
  if (self->float_cfg_locked != 0) {
    cairo_region_t* empty = cairo_region_create();
    gdk_window_input_shape_combine_region(gw, empty, 0, 0);
    cairo_region_destroy(empty);
  } else {
    gdk_window_input_shape_combine_region(gw, nullptr, 0, 0);
  }
}

static gboolean on_float_map_event(GtkWidget* widget, GdkEvent* event,
                                   gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  float_apply_input_shape(self);
  if (self->float_window != nullptr && self->channel != nullptr) {
    int x = 0, y = 0;
    gtk_window_get_position(self->float_window, &x, &y);
    float_send_moved(self, x, y);
  }
  return FALSE;
}

static void on_float_menu_lock_toggled(GtkCheckMenuItem* item,
                                       gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->float_cfg_locked = gtk_check_menu_item_get_active(item) ? 1 : 0;
  float_apply_input_shape(self);
  if (self->float_area != nullptr) gtk_widget_queue_draw(self->float_area);
  if (self->channel != nullptr) {
    FlValue* args = fl_value_new_bool(self->float_cfg_locked != 0);
    fl_method_channel_invoke_method(self->channel, "floatLockChanged", args,
                                    nullptr, nullptr, nullptr);
    fl_value_unref(args);
  }
}

static void on_float_menu_close(GtkMenuItem* item, gpointer user_data) {
  float_stop(MY_APPLICATION(user_data), TRUE);
}

static void on_float_menu_deactivate(GtkMenu* menu, gpointer user_data) {
  gtk_widget_destroy(GTK_WIDGET(menu));
}

static void float_show_context_menu(MyApplication* self, GdkEventButton* event) {
  GtkWidget* menu = gtk_menu_new();
  GtkWidget* lock_item = gtk_check_menu_item_new_with_label("锁定位置（鼠标穿透）");
  gtk_check_menu_item_set_active(GTK_CHECK_MENU_ITEM(lock_item),
                                 self->float_cfg_locked != 0);
  g_signal_connect(lock_item, "toggled", G_CALLBACK(on_float_menu_lock_toggled),
                   self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), lock_item);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), gtk_separator_menu_item_new());
  GtkWidget* close_item = gtk_menu_item_new_with_label("关闭悬浮歌词");
  g_signal_connect(close_item, "activate", G_CALLBACK(on_float_menu_close),
                   self);
  gtk_menu_shell_append(GTK_MENU_SHELL(menu), close_item);
  gtk_widget_show_all(menu);
  gtk_menu_attach_to_widget(GTK_MENU(menu), self->float_area, nullptr);
  g_signal_connect(menu, "deactivate", G_CALLBACK(on_float_menu_deactivate),
                   nullptr);
  gtk_menu_popup_at_pointer(GTK_MENU(menu), (GdkEvent*)event);
}

static gboolean on_float_button_press(GtkWidget* widget, GdkEventButton* event,
                                      gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (event->type != GDK_BUTTON_PRESS) return FALSE;
  if (event->button == 3) {
    float_show_context_menu(self, event);
    return TRUE;
  }
  if (event->button != 1) return FALSE;
  if (self->float_cfg_locked != 0) return FALSE;
  GtkWindow* win = GTK_WINDOW(gtk_widget_get_toplevel(widget));
  if (win == nullptr) return FALSE;
  GdkDisplay* display = gdk_window_get_display(event->window);
  if (display == nullptr || !GDK_IS_X11_DISPLAY(display)) {
    // Wayland 不允许客户端直接改目标坐标，交给合成器原生移动。
    gtk_window_begin_move_drag(win, (gint)event->button, (gint)event->x_root,
                               (gint)event->y_root, event->time);
    return TRUE;
  }
  int wx = 0, wy = 0;
  gtk_window_get_position(win, &wx, &wy);
  self->float_dragging = TRUE;
  self->float_drag_off_x = (int)event->x_root - wx;
  self->float_drag_off_y = (int)event->y_root - wy;
  return TRUE;
}

static gboolean on_float_motion(GtkWidget* widget, GdkEventMotion* event,
                                gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (!self->float_dragging || self->float_window == nullptr) return FALSE;
  gtk_window_move(self->float_window,
                  (int)event->x_root - self->float_drag_off_x,
                  (int)event->y_root - self->float_drag_off_y);
  return TRUE;
}

static gboolean on_float_button_release(GtkWidget* widget, GdkEventButton* event,
                                        gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (event->button != 1 || !self->float_dragging) return FALSE;
  self->float_dragging = FALSE;
  if (self->float_window == nullptr) return FALSE;
  int nx = 0, ny = 0;
  gtk_window_get_position(self->float_window, &nx, &ny);
  int ww = 0, wh = 0;
  gtk_window_get_size(self->float_window, &ww, &wh);
  if (ww <= 0) ww = self->float_req_w;
  if (wh <= 0) wh = self->float_cur_h;
  GdkRectangle wa;
  if (float_get_workarea(&wa)) {
    if (nx < wa.x) nx = wa.x;
    if (ny < wa.y) ny = wa.y;
    if (nx + ww > wa.x + wa.width) nx = wa.x + wa.width - ww;
    if (ny + wh > wa.y + wa.height) ny = wa.y + wa.height - wh;
    const int left = wa.x;
    const int center = wa.x + (wa.width - ww) / 2;
    const int right = wa.x + wa.width - ww;
    const int cands[3] = {left, center, right};
    int best = nx;
    int bestd = 25;
    for (int i = 0; i < 3; ++i) {
      int d = nx > cands[i] ? nx - cands[i] : cands[i] - nx;
      if (d < bestd) {
        bestd = d;
        best = cands[i];
      }
    }
    if (bestd <= 24) nx = best;
  }
  gtk_window_move(self->float_window, nx, ny);
  float_send_moved(self, nx, ny);
  return TRUE;
}

static void on_float_window_destroy(GtkWidget* widget, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gboolean was_alive = self->float_alive;
  const gboolean external = !self->float_stopping;
  self->float_window = nullptr;
  self->float_area = nullptr;
  self->float_alive = FALSE;
  self->float_dragging = FALSE;
  if (external && was_alive && self->channel != nullptr) {
    FlValue* args = fl_value_new_null();
    fl_method_channel_invoke_method(self->channel, "floatClosed", args, nullptr,
                                    nullptr, nullptr);
    fl_value_unref(args);
  }
}

static void float_stop(MyApplication* self, gboolean notify_dart) {
  const gboolean had = self->float_alive;
  if (self->float_window != nullptr) {
    self->float_stopping = TRUE;
    GtkWindow* win = self->float_window;
    self->float_window = nullptr;
    self->float_area = nullptr;
    self->float_dragging = FALSE;
    gtk_widget_destroy(GTK_WIDGET(win));
    self->float_stopping = FALSE;
  }
  self->float_alive = FALSE;
  self->float_dragging = FALSE;
  if (notify_dart && had && self->channel != nullptr) {
    FlValue* args = fl_value_new_null();
    fl_method_channel_invoke_method(self->channel, "floatClosed", args, nullptr,
                                    nullptr, nullptr);
    fl_value_unref(args);
  }
}

static void float_apply_config(MyApplication* self) {
  if (self->float_window != nullptr) {
    gtk_window_set_keep_above(self->float_window,
                              self->float_cfg_on_top != 0);
    // 大字号 / 大字样式时自动加高窗口，避免文字被裁切。
    int base = self->float_cfg_font_size;
    if (base < 12) base = 12;
    const double main_px =
        self->float_cfg_style == 2 ? base * 1.30 : base * 1.15;
    double sub_px = base * 0.62;
    if (sub_px < 11.0) sub_px = 11.0;
    const gboolean show_sub =
        self->float_cfg_show_sub != 0 && self->float_cfg_style != 0;
    double need = main_px * 1.25 + 12.0 +
                  (show_sub ? sub_px * 1.25 + 8.0 : 0.0);
    int nh = (int)need;
    if (nh < self->float_req_h) nh = self->float_req_h;
    if (nh != self->float_cur_h) {
      self->float_cur_h = nh;
      gtk_window_resize(self->float_window, self->float_req_w, nh);
    }
  }
  float_apply_input_shape(self);
  if (self->float_area != nullptr) gtk_widget_queue_draw(self->float_area);
}

static void float_update(MyApplication* self, const gchar* main_text,
                         const gchar* sub_text, double progress,
                         gboolean word_timing);

static gboolean float_demo_tick(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  float_update(self, "爱就像蓝天白云 晴空万里", "副行：测试歌词 · 卡拉OK 进度", 0.45,
               TRUE);
  return FALSE;
}

static gboolean float_start(MyApplication* self, int x, int y, int w, int h) {
  if (self->float_window != nullptr) return TRUE;
  if (w < 200) w = 200;
  if (h < 60) h = 60;
  self->float_req_w = w;
  self->float_req_h = h;
  self->float_cur_h = h;
  if (self->float_main == nullptr) self->float_main = g_strdup("");
  if (self->float_sub == nullptr) self->float_sub = g_strdup("");
  self->float_progress = 0.0;
  self->float_word_timing = TRUE;
  self->float_dragging = FALSE;

  GtkWindow* win = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
  gtk_window_set_title(win, "音乐 歌词");
  gtk_window_set_decorated(win, FALSE);
  gtk_window_set_resizable(win, FALSE);
  gtk_window_set_skip_taskbar_hint(win, TRUE);
  gtk_window_set_skip_pager_hint(win, TRUE);
  gtk_window_set_accept_focus(win, FALSE);
  gtk_window_set_focus_on_map(win, FALSE);
  gtk_window_set_type_hint(win, GDK_WINDOW_TYPE_HINT_UTILITY);
  gtk_window_set_keep_above(win, self->float_cfg_on_top != 0);
  // 字号较大时直接按配置算出足够高的初始窗口。
  {
    int base = self->float_cfg_font_size;
    if (base < 12) base = 12;
    const double main_px =
        self->float_cfg_style == 2 ? base * 1.30 : base * 1.15;
    double sub_px = base * 0.62;
    if (sub_px < 11.0) sub_px = 11.0;
    const gboolean show_sub =
        self->float_cfg_show_sub != 0 && self->float_cfg_style != 0;
    int nh = (int)(main_px * 1.25 + 12.0 +
                   (show_sub ? sub_px * 1.25 + 8.0 : 0.0));
    if (nh > h) {
      h = nh;
      self->float_cur_h = h;
    }
  }
  gtk_window_set_default_size(win, w, h);

  GdkScreen* screen = gtk_widget_get_screen(GTK_WIDGET(win));
  GdkVisual* rgba_visual =
      screen != nullptr ? gdk_screen_get_rgba_visual(screen) : nullptr;
  self->float_composited =
      (screen != nullptr && gdk_screen_is_composited(screen) &&
       rgba_visual != nullptr)
          ? TRUE
          : FALSE;
  if (self->float_composited) {
    gtk_widget_set_visual(GTK_WIDGET(win), rgba_visual);
  }
  gtk_widget_set_app_paintable(GTK_WIDGET(win), TRUE);

  GtkWidget* area = gtk_drawing_area_new();
  gtk_widget_set_size_request(area, w, h);
  gtk_widget_add_events(area, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK |
                                  GDK_BUTTON1_MOTION_MASK);
  gtk_container_add(GTK_CONTAINER(win), area);
  self->float_window = win;
  self->float_area = area;
  self->float_alive = TRUE;

  g_signal_connect(win, "destroy", G_CALLBACK(on_float_window_destroy), self);
  g_signal_connect(win, "map-event", G_CALLBACK(on_float_map_event), self);
  g_signal_connect(area, "draw", G_CALLBACK(on_float_draw), self);
  g_signal_connect(area, "button-press-event",
                   G_CALLBACK(on_float_button_press), self);
  g_signal_connect(area, "button-release-event",
                   G_CALLBACK(on_float_button_release), self);
  g_signal_connect(area, "motion-notify-event", G_CALLBACK(on_float_motion),
                   self);

  // 初始位置：默认水平居中、距顶 48（与 Windows 版一致），夹在工作区内。
  int px = x;
  int py = y;
  GdkRectangle wa;
  if (float_get_workarea(&wa)) {
    if (px < 0) px = wa.x + (wa.width - w) / 2;
    if (py < 0) py = wa.y + 48;
    if (px < wa.x) px = wa.x;
    if (py < wa.y) py = wa.y;
    if (px + w > wa.x + wa.width) px = wa.x + wa.width - w;
    if (py + h > wa.y + wa.height) py = wa.y + wa.height - h;
  } else {
    if (px < 0) px = 0;
    if (py < 0) py = 48;
  }
  gtk_window_move(win, px, py);
  gtk_widget_show_all(GTK_WIDGET(win));
  float_apply_input_shape(self);
  gtk_widget_queue_draw(area);
  if (g_getenv("MUSIC_FLOAT_DEMO") != nullptr) {
    g_timeout_add(1200, float_demo_tick, self);
  }
  return TRUE;
}

static void float_update(MyApplication* self, const gchar* main_text,
                         const gchar* sub_text, double progress,
                         gboolean word_timing) {
  g_free(self->float_main);
  self->float_main = g_strdup(main_text != nullptr ? main_text : "");
  g_free(self->float_sub);
  self->float_sub = g_strdup(sub_text != nullptr ? sub_text : "");
  self->float_word_timing = word_timing;
  if (progress < 0.0) progress = 0.0;
  if (progress > 1.0) progress = 1.0;
  self->float_progress = word_timing ? progress : 1.0;
  if (self->float_area != nullptr) gtk_widget_queue_draw(self->float_area);
}

static void float_set_pos(MyApplication* self, int x, int y) {
  if (self->float_window == nullptr) return;
  gtk_window_move(self->float_window, x, y);
}


// ---------------------------------------------------------------- MPRIS 媒体会话
//
// 把播放器注册成桌面媒体控件（GNOME / KDE / XFCE 的媒体小组件、锁屏媒体卡、
// 键盘媒体键都走这套 D-Bus 标准）：
//   * 总线名 org.mpris.MediaPlayer2.music，对象路径 /org/mpris/MediaPlayer2
//   * 暴露 org.mpris.MediaPlayer2 + org.mpris.MediaPlayer2.Player
//   * Dart 侧 mediaUpdate/mediaStatus/mediaPosition 推送元数据与状态
//   * 媒体键/浮层按钮 → send_action（1 切播 2 播 3 停 4 下一首 5 上一首 6 停止），
//     Seek/SetPosition → mediaSeek + 9，由 Dart main.dart 现有 250ms 轮询处理

static const gchar kMprisXml[] =
    "<node>"
    " <interface name='org.mpris.MediaPlayer2'>"
    "  <method name='Raise'/>"
    "  <method name='Quit'/>"
    "  <property name='CanQuit' type='b' access='read'/>"
    "  <property name='CanRaise' type='b' access='read'/>"
    "  <property name='HasTrackList' type='b' access='read'/>"
    "  <property name='Identity' type='s' access='read'/>"
    "  <property name='DesktopEntry' type='s' access='read'/>"
    "  <property name='Fullscreen' type='b' access='readwrite'/>"
    "  <property name='SupportedUriSchemes' type='as' access='read'/>"
    "  <property name='SupportedMimeTypes' type='as' access='read'/>"
    " </interface>"
    " <interface name='org.mpris.MediaPlayer2.Player'>"
    "  <method name='Next'/>"
    "  <method name='Previous'/>"
    "  <method name='Pause'/>"
    "  <method name='PlayPause'/>"
    "  <method name='Stop'/>"
    "  <method name='Play'/>"
    "  <method name='Seek'>"
    "   <arg name='Offset' type='x' direction='in'/>"
    "  </method>"
    "  <method name='SetPosition'>"
    "   <arg name='TrackId' type='o' direction='in'/>"
    "   <arg name='Position' type='x' direction='in'/>"
    "  </method>"
    "  <method name='OpenUri'>"
    "   <arg name='Uri' type='s' direction='in'/>"
    "  </method>"
    "  <signal name='Seeked'>"
    "   <arg name='Position' type='x'/>"
    "  </signal>"
    "  <property name='PlaybackStatus' type='s' access='read'/>"
    "  <property name='LoopStatus' type='s' access='readwrite'/>"
    "  <property name='Rate' type='d' access='readwrite'/>"
    "  <property name='Shuffle' type='b' access='readwrite'/>"
    "  <property name='Metadata' type='a{sv}' access='read'/>"
    "  <property name='Volume' type='d' access='readwrite'/>"
    "  <property name='Position' type='x' access='read'/>"
    "  <property name='MinimumRate' type='d' access='read'/>"
    "  <property name='MaximumRate' type='d' access='read'/>"
    "  <property name='CanGoNext' type='b' access='read'/>"
    "  <property name='CanGoPrevious' type='b' access='read'/>"
    "  <property name='CanPlay' type='b' access='read'/>"
    "  <property name='CanPause' type='b' access='read'/>"
    "  <property name='CanSeek' type='b' access='read'/>"
    "  <property name='CanControl' type='b' access='read'/>"
    " </interface>"
    "</node>";

static gint64 mpris_position_us(MyApplication* self) {
  gint64 pos_ms = self->mpris_pos_ms;
  if (self->mpris_playing) {
    pos_ms += (g_get_monotonic_time() - self->mpris_pos_at_us) / 1000;
  }
  if (self->mpris_duration_ms > 0 && pos_ms > self->mpris_duration_ms) {
    pos_ms = self->mpris_duration_ms;
  }
  if (pos_ms < 0) pos_ms = 0;
  return pos_ms * 1000;
}

static GVariant* mpris_build_metadata(MyApplication* self) {
  GVariantBuilder b;
  g_variant_builder_init(&b, G_VARIANT_TYPE("a{sv}"));
  g_variant_builder_add(
      &b, "{sv}", "mpris:trackid",
      g_variant_new_object_path(self->mpris_track_id != nullptr
                                    ? self->mpris_track_id
                                    : "/io/github/ciaotanjiajun/music/track/0"));
  if (self->mpris_duration_ms > 0) {
    g_variant_builder_add(
        &b, "{sv}", "mpris:length",
        g_variant_new_int64((gint64)self->mpris_duration_ms * 1000));
  }
  if (self->mpris_title != nullptr && *self->mpris_title != '\0') {
    g_variant_builder_add(&b, "{sv}", "xesam:title",
                          g_variant_new_string(self->mpris_title));
  }
  if (self->mpris_artist != nullptr && *self->mpris_artist != '\0') {
    gchar** parts = g_strsplit(self->mpris_artist, " / ", -1);
    GVariantBuilder arr;
    g_variant_builder_init(&arr, G_VARIANT_TYPE("as"));
    for (int i = 0; parts[i] != nullptr; ++i) {
      g_variant_builder_add(&arr, "s", parts[i]);
    }
    g_strfreev(parts);
    g_variant_builder_add(&b, "{sv}", "xesam:artist",
                          g_variant_builder_end(&arr));
  }
  if (self->mpris_album != nullptr && *self->mpris_album != '\0') {
    g_variant_builder_add(&b, "{sv}", "xesam:album",
                          g_variant_new_string(self->mpris_album));
  }
  if (self->mpris_art_url != nullptr && *self->mpris_art_url != '\0') {
    g_variant_builder_add(&b, "{sv}", "mpris:artUrl",
                          g_variant_new_string(self->mpris_art_url));
  }
  return g_variant_builder_end(&b);
}

static void mpris_emit(MyApplication* self, GVariantBuilder* props) {
  if (self->mpris_conn == nullptr || props == nullptr) return;
  GVariantBuilder invalid;
  g_variant_builder_init(&invalid, G_VARIANT_TYPE("as"));
  GError* err = nullptr;
  g_dbus_connection_emit_signal(
      self->mpris_conn, nullptr, "/org/mpris/MediaPlayer2",
      "org.freedesktop.DBus.Properties", "PropertiesChanged",
      g_variant_new("(sa{sv}as)", "org.mpris.MediaPlayer2.Player", props,
                    &invalid),
      &err);
  if (err != nullptr) g_error_free(err);
}

static void mpris_emit_metadata(MyApplication* self) {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  g_variant_builder_add(&props, "{sv}", "Metadata",
                        mpris_build_metadata(self));
  mpris_emit(self, &props);
}

static void mpris_emit_status(MyApplication* self) {
  const char* st = self->mpris_status == 1
                       ? "Playing"
                       : (self->mpris_status == 0 ? "Paused" : "Stopped");
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  g_variant_builder_add(&props, "{sv}", "PlaybackStatus",
                        g_variant_new_string(st));
  mpris_emit(self, &props);
}

static void mpris_send_seek(MyApplication* self, int ms) {
  if (ms < 0) ms = 0;
  if (self->mpris_duration_ms > 0 && ms > self->mpris_duration_ms) {
    ms = self->mpris_duration_ms;
  }
  self->mpris_pos_ms = ms;
  self->mpris_pos_at_us = g_get_monotonic_time();
  if (self->mpris_conn != nullptr) {
    GError* err = nullptr;
    g_dbus_connection_emit_signal(
        self->mpris_conn, nullptr, "/org/mpris/MediaPlayer2",
        "org.mpris.MediaPlayer2.Player", "Seeked",
        g_variant_new("(x)", (gint64)ms * 1000), &err);
    if (err != nullptr) g_error_free(err);
  }
  if (self->channel != nullptr) {
    FlValue* args = fl_value_new_int(ms);
    fl_method_channel_invoke_method(self->channel, "mediaSeek", args, nullptr,
                                    nullptr, nullptr);
    fl_value_unref(args);
  }
  send_action(self, 9);
}

static void mpris_method_call(GDBusConnection* connection,
                              const gchar* sender, const gchar* object_path,
                              const gchar* interface_name,
                              const gchar* method_name, GVariant* parameters,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(interface_name, "org.mpris.MediaPlayer2") == 0) {
    if (g_strcmp0(method_name, "Raise") == 0) {
      show_main(self);
      g_dbus_method_invocation_return_value(invocation, nullptr);
      return;
    }
    if (g_strcmp0(method_name, "Quit") == 0) {
      g_dbus_method_invocation_return_value(invocation, nullptr);
      on_tray_quit(self);
      return;
    }
  } else if (g_strcmp0(interface_name, "org.mpris.MediaPlayer2.Player") == 0) {
    if (g_strcmp0(method_name, "Next") == 0) {
      send_action(self, 4);
    } else if (g_strcmp0(method_name, "Previous") == 0) {
      send_action(self, 5);
    } else if (g_strcmp0(method_name, "PlayPause") == 0) {
      send_action(self, 1);
    } else if (g_strcmp0(method_name, "Play") == 0) {
      send_action(self, 2);
    } else if (g_strcmp0(method_name, "Pause") == 0) {
      send_action(self, 3);
    } else if (g_strcmp0(method_name, "Stop") == 0) {
      send_action(self, 6);
    } else if (g_strcmp0(method_name, "Seek") == 0) {
      gint64 offset = 0;
      if (parameters != nullptr) {
        g_variant_get(parameters, "(x)", &offset);
      }
      gint64 cur_ms = mpris_position_us(self) / 1000;
      gint64 target = cur_ms + offset / 1000;
      if (target < 0) target = 0;
      mpris_send_seek(self, (int)target);
    } else if (g_strcmp0(method_name, "SetPosition") == 0) {
      const gchar* track = nullptr;
      gint64 pos_us = 0;
      if (parameters != nullptr) {
        g_variant_get(parameters, "(&ox)", &track, &pos_us);
      }
      mpris_send_seek(self, (int)(pos_us / 1000));
    } else if (g_strcmp0(method_name, "OpenUri") == 0) {
      // 暂不支持外部 URI 直接投喂，返回成功避免客户端卡住。
    }
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  g_dbus_method_invocation_return_value(invocation, nullptr);
}

static GVariant* mpris_get_property(GDBusConnection* connection,
                                    const gchar* sender,
                                    const gchar* object_path,
                                    const gchar* interface_name,
                                    const gchar* property_name,
                                    GError** error, gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (g_strcmp0(interface_name, "org.mpris.MediaPlayer2") == 0) {
    if (g_strcmp0(property_name, "CanQuit") == 0 ||
        g_strcmp0(property_name, "CanRaise") == 0) {
      return g_variant_new_boolean(TRUE);
    }
    if (g_strcmp0(property_name, "HasTrackList") == 0) {
      return g_variant_new_boolean(FALSE);
    }
    if (g_strcmp0(property_name, "Identity") == 0) {
      return g_variant_new_string("音乐");
    }
    if (g_strcmp0(property_name, "DesktopEntry") == 0) {
      return g_variant_new_string("music");
    }
    if (g_strcmp0(property_name, "Fullscreen") == 0) {
      return g_variant_new_boolean(FALSE);
    }
    if (g_strcmp0(property_name, "SupportedUriSchemes") == 0 ||
        g_strcmp0(property_name, "SupportedMimeTypes") == 0) {
      GVariantBuilder b;
      g_variant_builder_init(&b, G_VARIANT_TYPE("as"));
      return g_variant_builder_end(&b);
    }
  } else if (g_strcmp0(interface_name, "org.mpris.MediaPlayer2.Player") == 0) {
    if (g_strcmp0(property_name, "PlaybackStatus") == 0) {
      return g_variant_new_string(self->mpris_status == 1
                                      ? "Playing"
                                      : (self->mpris_status == 0 ? "Paused"
                                                                 : "Stopped"));
    }
    if (g_strcmp0(property_name, "LoopStatus") == 0) {
      return g_variant_new_string("None");
    }
    if (g_strcmp0(property_name, "Rate") == 0 ||
        g_strcmp0(property_name, "MinimumRate") == 0 ||
        g_strcmp0(property_name, "MaximumRate") == 0) {
      return g_variant_new_double(1.0);
    }
    if (g_strcmp0(property_name, "Shuffle") == 0) {
      return g_variant_new_boolean(FALSE);
    }
    if (g_strcmp0(property_name, "Metadata") == 0) {
      return mpris_build_metadata(self);
    }
    if (g_strcmp0(property_name, "Volume") == 0) {
      return g_variant_new_double(1.0);
    }
    if (g_strcmp0(property_name, "Position") == 0) {
      return g_variant_new_int64(mpris_position_us(self));
    }
    if (g_strcmp0(property_name, "CanGoNext") == 0 ||
        g_strcmp0(property_name, "CanGoPrevious") == 0 ||
        g_strcmp0(property_name, "CanPlay") == 0 ||
        g_strcmp0(property_name, "CanPause") == 0 ||
        g_strcmp0(property_name, "CanSeek") == 0 ||
        g_strcmp0(property_name, "CanControl") == 0) {
      return g_variant_new_boolean(TRUE);
    }
  }
  return nullptr;
}

static gboolean mpris_set_property(GDBusConnection* connection,
                                   const gchar* sender,
                                   const gchar* object_path,
                                   const gchar* interface_name,
                                   const gchar* property_name,
                                   GVariant* value, GError** error,
                                   gpointer user_data) {
  // LoopStatus / Rate / Shuffle / Volume 只读语义即可，静默接受不报错。
  return TRUE;
}

static const GDBusInterfaceVTable mpris_vtable = {
    &mpris_method_call,
    &mpris_get_property,
    &mpris_set_property,
    {nullptr},
};

static gchar* mpris_art_uri_from_cover(const gchar* cover) {
  if (cover == nullptr) return nullptr;
  gchar* t = g_strdup(cover);
  g_strstrip(t);
  if (*t == '\0') {
    g_free(t);
    return nullptr;
  }
  gchar* uri = nullptr;
  if (g_str_has_prefix(t, "http://") || g_str_has_prefix(t, "https://") ||
      g_str_has_prefix(t, "file://")) {
    uri = g_strdup(t);
  } else if (g_path_is_absolute(t)) {
    uri = g_filename_to_uri(t, nullptr, nullptr);
  }
  g_free(t);
  return uri;
}

static void mpris_clear_art(MyApplication* self, gboolean unlink_file) {
  if (unlink_file && self->mpris_art_path != nullptr) {
    g_remove(self->mpris_art_path);
  }
  g_clear_pointer(&self->mpris_art_path, g_free);
  g_clear_pointer(&self->mpris_art_url, g_free);
}

static gboolean media_init(MyApplication* self) {
  if (self->mpris_conn != nullptr) return TRUE;
  GError* err = nullptr;
  GDBusConnection* conn = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &err);
  if (conn == nullptr) {
    if (err != nullptr) {
      g_warning("MPRIS: session bus unavailable: %s", err->message);
      g_error_free(err);
    }
    return FALSE;
  }
  GDBusNodeInfo* node = g_dbus_node_info_new_for_xml(kMprisXml, &err);
  if (node == nullptr) {
    if (err != nullptr) {
      g_warning("MPRIS: bad introspection xml: %s", err->message);
      g_error_free(err);
    }
    g_object_unref(conn);
    return FALSE;
  }
  guint root_id = 0;
  guint player_id = 0;
  for (int i = 0; node->interfaces[i] != nullptr; ++i) {
    GDBusInterfaceInfo* iface = node->interfaces[i];
    GError* reg_err = nullptr;
    guint id = g_dbus_connection_register_object(
        conn, "/org/mpris/MediaPlayer2", iface, &mpris_vtable, self, nullptr,
        &reg_err);
    if (id == 0) {
      if (reg_err != nullptr) {
        g_warning("MPRIS: register %s failed: %s", iface->name,
                  reg_err->message);
        g_error_free(reg_err);
      }
      continue;
    }
    if (g_strcmp0(iface->name, "org.mpris.MediaPlayer2") == 0) {
      root_id = id;
    } else if (g_strcmp0(iface->name, "org.mpris.MediaPlayer2.Player") == 0) {
      player_id = id;
    }
  }
  g_dbus_node_info_unref(node);
  if (root_id == 0 || player_id == 0) {
    if (root_id != 0) {
      g_dbus_connection_unregister_object(conn, root_id);
    }
    if (player_id != 0) {
      g_dbus_connection_unregister_object(conn, player_id);
    }
    g_object_unref(conn);
    return FALSE;
  }
  // 申请总线名 org.mpris.MediaPlayer2.music（桌面媒体控件靠这个前缀发现播放器）。
  // DO_NOT_QUEUE：已经被别的实例占用时直接失败并留日志，不要静默排队。
  GVariant* reply = g_dbus_connection_call_sync(
      conn, "org.freedesktop.DBus", "/org/freedesktop/DBus",
      "org.freedesktop.DBus", "RequestName",
      g_variant_new("(su)", "org.mpris.MediaPlayer2.music", 0x4),
      G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, -1, nullptr, &err);
  guint32 name_result = 0;
  if (reply != nullptr) {
    g_variant_get(reply, "(u)", &name_result);
    g_variant_unref(reply);
  }
  if (err != nullptr) {
    g_warning("MPRIS: RequestName failed: %s", err->message);
    g_error_free(err);
  }
  if (name_result != 1 && name_result != 4) {  // PRIMARY_OWNER / ALREADY_OWNER
    g_warning("MPRIS: bus name not acquired (result=%u)", name_result);
    g_dbus_connection_unregister_object(conn, root_id);
    g_dbus_connection_unregister_object(conn, player_id);
    g_object_unref(conn);
    return FALSE;
  }
  self->mpris_conn = conn;
  self->mpris_reg_root_id = root_id;
  self->mpris_reg_player_id = player_id;
  return TRUE;
}

static void media_update(MyApplication* self, const gchar* title,
                         const gchar* artist, const gchar* album,
                         int duration_ms, const gchar* cover_url) {
  g_free(self->mpris_title);
  self->mpris_title = g_strdup(title != nullptr ? title : "");
  g_free(self->mpris_artist);
  self->mpris_artist = g_strdup(artist != nullptr ? artist : "");
  g_free(self->mpris_album);
  self->mpris_album = g_strdup(album != nullptr ? album : "");
  self->mpris_duration_ms = duration_ms > 0 ? duration_ms : 0;
  self->mpris_pos_ms = 0;
  self->mpris_pos_at_us = g_get_monotonic_time();
  // 切歌时先清掉上一首的缓存封面，避免新曲没有封面时继续显示旧专辑图。
  mpris_clear_art(self, TRUE);
  self->mpris_art_url = mpris_art_uri_from_cover(cover_url);
  g_free(self->mpris_track_id);
  self->mpris_track_seq++;
  // D-Bus object path 的每个路径段不能以数字开头（track/1 不合规范）。
  self->mpris_track_id = g_strdup_printf(
      "/io/github/ciaotanjiajun/music/track/t%u", self->mpris_track_seq);
  mpris_emit_metadata(self);
}

static void media_status(MyApplication* self, gboolean playing) {
  self->mpris_pos_ms = (int)(mpris_position_us(self) / 1000);
  self->mpris_pos_at_us = g_get_monotonic_time();
  self->mpris_playing = playing;
  self->mpris_status = playing ? 1 : 0;
  mpris_emit_status(self);
}

static void media_position(MyApplication* self, int pos_ms, int duration_ms) {
  if (duration_ms > 0) self->mpris_duration_ms = duration_ms;
  if (pos_ms < 0) pos_ms = 0;
  self->mpris_pos_ms = pos_ms;
  self->mpris_pos_at_us = g_get_monotonic_time();
}

static void media_thumb(MyApplication* self, FlValue* bytes) {
  if (bytes == nullptr || fl_value_get_type(bytes) != FL_VALUE_TYPE_UINT8_LIST) {
    return;
  }
  const size_t len = fl_value_get_length(bytes);
  const uint8_t* data = fl_value_get_uint8_list(bytes);
  if (data == nullptr || len < 4) return;
  const gboolean png = data[0] == 0x89 && data[1] == 0x50 &&
                       data[2] == 0x4E && data[3] == 0x47;
  gchar* dir = g_build_filename(g_get_user_cache_dir(), "music", nullptr);
  g_mkdir_with_parents(dir, 0700);
  // 每首歌用独立文件名，保证 mpris:artUrl 随切歌变化（固定文件名会被桌面缓存旧图）。
  gchar* name = g_strdup_printf("mpris_cover_%u.%s", self->mpris_track_seq,
                                png ? "png" : "jpg");
  gchar* path = g_build_filename(dir, name, nullptr);
  g_free(name);
  g_free(dir);
  if (!g_file_set_contents(path, (const gchar*)data, (gssize)len, nullptr)) {
    g_free(path);
    return;
  }
  gchar* uri = g_filename_to_uri(path, nullptr, nullptr);
  if (uri == nullptr) {
    g_free(path);
    return;
  }
  if (self->mpris_art_path != nullptr &&
      g_strcmp0(self->mpris_art_path, path) != 0) {
    g_remove(self->mpris_art_path);
  }
  g_free(self->mpris_art_path);
  self->mpris_art_path = g_strdup(path);
  g_free(path);
  g_free(self->mpris_art_url);
  self->mpris_art_url = uri;
  mpris_emit_metadata(self);
}

static void media_shutdown(MyApplication* self) {
  if (self->mpris_conn != nullptr) {
    if (self->mpris_reg_root_id != 0) {
      g_dbus_connection_unregister_object(self->mpris_conn,
                                          self->mpris_reg_root_id);
    }
    if (self->mpris_reg_player_id != 0) {
      g_dbus_connection_unregister_object(self->mpris_conn,
                                          self->mpris_reg_player_id);
    }
    g_dbus_connection_call_sync(
        self->mpris_conn, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "ReleaseName",
        g_variant_new("(s)", "org.mpris.MediaPlayer2.music"), nullptr,
        G_DBUS_CALL_FLAGS_NONE, 2000, nullptr, nullptr);
    g_clear_object(&self->mpris_conn);
  }
  self->mpris_reg_root_id = 0;
  self->mpris_reg_player_id = 0;
  self->mpris_playing = FALSE;
  self->mpris_status = -1;
}

static void method_call_cb(FlMethodChannel* channel, FlMethodCall* method_call,
                           gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);
  g_autoptr(FlMethodResponse) response = nullptr;

  if (g_strcmp0(method, "start") == 0) {
    gboolean close_to_tray = TRUE;
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
      FlValue* v = fl_value_lookup_string(args, "closeToTray");
      if (v != nullptr && fl_value_get_type(v) == FL_VALUE_TYPE_BOOL) {
        close_to_tray = fl_value_get_bool(v);
      }
    }
    self->close_to_tray = close_to_tray;
    gboolean ok = ensure_tray(self);
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(ok)));
  } else if (g_strcmp0(method, "setCloseToTray") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL) {
      self->close_to_tray = fl_value_get_bool(args);
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "showMain") == 0) {
    show_main(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "setTip") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
      update_tip(self, fl_value_get_string(args));
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "trayAlive") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(self->tray_active)));
  } else if (g_strcmp0(method, "mainVisible") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(self->main_visible)));
  } else if (g_strcmp0(method, "floatStart") == 0) {
    const int x = float_map_int(args, "x", -1);
    const int y = float_map_int(args, "y", -1);
    const int w = float_map_int(args, "w", 880);
    const int h = float_map_int(args, "h", 116);
    const gboolean ok = float_start(self, x, y, w, h);
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(ok)));
  } else if (g_strcmp0(method, "floatUpdate") == 0) {
    const gchar* main_text = float_map_str(args, "main");
    const gchar* sub_text = float_map_str(args, "sub");
    const double progress = float_map_double(args, "progress", 0.0);
    const gboolean word_timing = float_map_bool(args, "wordTiming", TRUE);
    float_update(self, main_text, sub_text, progress, word_timing);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "floatSetPos") == 0) {
    float_set_pos(self, float_map_int(args, "x", 0),
                  float_map_int(args, "y", 0));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "floatStop") == 0) {
    float_stop(self, FALSE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "floatAlive") == 0) {
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(
        fl_value_new_bool(self->float_alive)));
  } else if (g_strcmp0(method, "floatSetConfig") == 0) {
    int v = float_map_int(args, "fontSize", self->float_cfg_font_size);
    self->float_cfg_font_size = v < 12 ? 12 : (v > 96 ? 96 : v);
    v = float_map_int(args, "opacity", self->float_cfg_opacity);
    self->float_cfg_opacity = v < 10 ? 10 : (v > 100 ? 100 : v);
    self->float_cfg_show_sub =
        float_map_bool(args, "showSub", self->float_cfg_show_sub != 0) ? 1 : 0;
    self->float_cfg_on_top =
        float_map_bool(args, "onTop", self->float_cfg_on_top != 0) ? 1 : 0;
    v = float_map_int(args, "style", self->float_cfg_style);
    self->float_cfg_style = v < 0 ? 0 : (v > 2 ? 2 : v);
    v = float_map_int(args, "weight", self->float_cfg_weight);
    self->float_cfg_weight = v < 0 ? 0 : (v > 4 ? 4 : v);
    self->float_cfg_locked =
        float_map_bool(args, "locked", self->float_cfg_locked != 0) ? 1 : 0;
    float_apply_config(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "floatSetColors") == 0) {
    const int base = float_map_int(args, "base", (int)self->float_col_base);
    const int hi = float_map_int(args, "hi", (int)self->float_col_hi);
    const int sub = float_map_int(args, "sub", (int)self->float_col_sub);
    self->float_col_base = (guint32)base;
    self->float_col_hi = (guint32)hi;
    self->float_col_sub = (guint32)sub;
    if (self->float_area != nullptr) gtk_widget_queue_draw(self->float_area);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "mediaInit") == 0) {
    const gboolean ok = media_init(self);
    response = FL_METHOD_RESPONSE(
        fl_method_success_response_new(fl_value_new_bool(ok)));
  } else if (g_strcmp0(method, "mediaUpdate") == 0) {
    media_update(self, float_map_str(args, "title"),
                 float_map_str(args, "artist"),
                 float_map_str(args, "album"),
                 float_map_int(args, "durationMs", 0),
                 float_map_str(args, "coverUrl"));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "mediaStatus") == 0) {
    const gboolean playing = args != nullptr &&
                             fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                             fl_value_get_bool(args);
    media_status(self, playing);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "mediaPosition") == 0) {
    media_position(self, float_map_int(args, "posMs", 0),
                   float_map_int(args, "durationMs", 0));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "mediaThumb") == 0) {
    media_thumb(self, args);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else if (g_strcmp0(method, "mediaShutdown") == 0) {
    media_shutdown(self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(method_call, response, &error)) {
    g_warning("Failed to respond to method call: %s", error->message);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // 已在运行（例如从托盘隐藏后再次点图标/菜单启动）：直接恢复主窗口。
  if (self->window != nullptr) {
    show_main(self);
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "音乐");
  self->window = window;
  self->main_visible = TRUE;
  g_signal_connect(window, "delete-event", G_CALLBACK(on_window_delete),
                   self);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // 壳层通道：托盘 / 关闭到托盘 / 悬浮提示，对齐 Dart 侧 LinuxShell。
  FlEngine* engine = fl_view_get_engine(view);
  FlBinaryMessenger* messenger = fl_engine_get_binary_messenger(engine);
  self->channel = fl_method_channel_new(
      messenger, "music/linux_shell",
      FL_METHOD_CODEC(fl_standard_method_codec_new()));
  fl_method_channel_set_method_call_handler(self->channel, method_call_cb,
                                            self, nullptr);

  // 不依赖 Dart 侧 mediaInit 的调用时机：窗口创建阶段就把 MPRIS 服务挂上
  // session bus（Dart 后面重复调用 mediaInit 是幂等的）。桌面媒体控件在应用
  // 启动后即可发现 org.mpris.MediaPlayer2.music。
  media_init(self);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // Perform any actions required at application startup.
  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  // 让 WM_CLASS 与安装的 music.desktop（StartupWMClass）和 MPRIS DesktopEntry
  // 保持一致；GDK 默认会把首字母大写，导致部分桌面匹配不到应用图标/媒体卡。
  gdk_set_program_class(APPLICATION_ID);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  float_stop(self, FALSE);
  media_shutdown(self);
  g_clear_pointer(&self->mpris_title, g_free);
  g_clear_pointer(&self->mpris_artist, g_free);
  g_clear_pointer(&self->mpris_album, g_free);
  g_clear_pointer(&self->mpris_art_url, g_free);
  g_clear_pointer(&self->mpris_art_path, g_free);
  g_clear_pointer(&self->mpris_track_id, g_free);
  g_clear_pointer(&self->float_main, g_free);
  g_clear_pointer(&self->float_sub, g_free);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_pointer(&self->tip, g_free);
  g_clear_object(&self->channel);
#ifdef HAVE_AYATANA_APPINDICATOR
  g_clear_object(&self->indicator);
#endif
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->float_cfg_font_size = 22;
  self->float_cfg_opacity = 100;
  self->float_cfg_show_sub = 0;
  self->float_cfg_on_top = 0;
  self->float_cfg_style = 1;
  self->float_cfg_weight = 2;
  self->float_cfg_locked = 0;
  self->float_col_base = 0x5F5555;  // rgb(85,85,95)
  self->float_col_hi = 0xFAF3F5;    // rgb(245,243,250)
  self->float_col_sub = 0x988E8E;   // rgb(142,142,152)
  self->float_req_w = 860;
  self->float_req_h = 120;
  self->float_cur_h = 120;
  self->mpris_status = -1;
  self->mpris_playing = FALSE;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  // 不设 G_APPLICATION_NON_UNIQUE：单实例，再次启动会把已有窗口（含隐藏到托盘的）
  // 重新唤起，而不是再开一个进程。
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", (GApplicationFlags)0,
                                     nullptr));
}
