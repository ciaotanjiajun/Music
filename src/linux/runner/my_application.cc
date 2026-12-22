#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef HAVE_AYATANA_APPINDICATOR
#include <libayatana-appindicator/app-indicator.h>
#endif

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
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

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
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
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

static void my_application_init(MyApplication* self) {}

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
