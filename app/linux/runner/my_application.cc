#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include <cstring>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  GtkWindow* window;
  // aued/window: lets the app size its own window (see lib/src/window.dart).
  FlMethodChannel* window_channel;
  // aued/dialogs: the system's Open and Save dialogs (see
  // lib/src/file_dialogs.dart).
  FlMethodChannel* dialogs_channel;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static gboolean window_has_state(GtkWindow* window, GdkWindowState flag) {
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  return gdk_window != nullptr &&
         (gdk_window_get_state(gdk_window) & flag) != 0;
}

// The usable area (without panels) of the screen the window is on.
static GdkRectangle work_area(GtkWindow* window) {
  GdkDisplay* display = gtk_widget_get_display(GTK_WIDGET(window));
  GdkWindow* gdk_window = gtk_widget_get_window(GTK_WIDGET(window));
  GdkMonitor* monitor =
      gdk_window != nullptr
          ? gdk_display_get_monitor_at_window(display, gdk_window)
          : nullptr;
  if (monitor == nullptr) monitor = gdk_display_get_primary_monitor(display);
  if (monitor == nullptr) monitor = gdk_display_get_monitor(display, 0);
  GdkRectangle area = {0, 0, 1280, 720};
  if (monitor != nullptr) gdk_monitor_get_workarea(monitor, &area);
  return area;
}

static void set_int(FlValue* map, const char* key, int value) {
  fl_value_set_string_take(map, key, fl_value_new_int(value));
}

static int get_int(FlValue* map, const char* key) {
  FlValue* value = fl_value_lookup_string(map, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_INT
             ? static_cast<int>(fl_value_get_int(value))
             : 0;
}

static void window_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                           gpointer user_data) {
  GtkWindow* window = MY_APPLICATION(user_data)->window;
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  g_autoptr(FlValue) result = nullptr;
  if (strcmp(method, "state") == 0) {
    int x, y, width, height;
    gtk_window_get_position(window, &x, &y);
    gtk_window_get_size(window, &width, &height);
    GdkRectangle work = work_area(window);
    result = fl_value_new_map();
    set_int(result, "x", x);
    set_int(result, "y", y);
    set_int(result, "width", width);
    set_int(result, "height", height);
    set_int(result, "work_x", work.x);
    set_int(result, "work_y", work.y);
    set_int(result, "work_width", work.width);
    set_int(result, "work_height", work.height);
    fl_value_set_string_take(result, "maximized",
                             fl_value_new_bool(gtk_window_is_maximized(window)));
    fl_value_set_string_take(
        result, "fullscreen",
        fl_value_new_bool(
            window_has_state(window, GDK_WINDOW_STATE_FULLSCREEN)));
  } else if (strcmp(method, "maximize") == 0) {
    gtk_window_maximize(window);
  } else if (strcmp(method, "restore") == 0) {
    gtk_window_unfullscreen(window);
    gtk_window_unmaximize(window);
  } else if (strcmp(method, "setFullscreen") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
        fl_value_get_bool(args)) {
      gtk_window_fullscreen(window);
    } else {
      gtk_window_unfullscreen(window);
    }
  } else if (strcmp(method, "setBounds") == 0 && args != nullptr &&
             fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    gtk_window_move(window, get_int(args, "x"), get_int(args, "y"));
    gtk_window_resize(window, MAX(get_int(args, "width"), 1),
                      MAX(get_int(args, "height"), 1));
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, result, nullptr);
}

static const gchar* get_string(FlValue* map, const char* key) {
  FlValue* value = map != nullptr && fl_value_get_type(map) == FL_VALUE_TYPE_MAP
                       ? fl_value_lookup_string(map, key)
                       : nullptr;
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : "";
}

// The dialog's answer: the chosen paths, none if it was cancelled.
static void dialog_response_cb(GtkNativeDialog* dialog, gint response,
                               gpointer user_data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(user_data);
  g_autoptr(FlValue) paths = fl_value_new_list();
  if (response == GTK_RESPONSE_ACCEPT) {
    GSList* files = gtk_file_chooser_get_filenames(GTK_FILE_CHOOSER(dialog));
    for (GSList* f = files; f != nullptr; f = f->next) {
      fl_value_append_take(paths,
                           fl_value_new_string(static_cast<gchar*>(f->data)));
    }
    g_slist_free_full(files, g_free);
  }
  fl_method_call_respond_success(call, paths, nullptr);
  g_object_unref(dialog);
}

// "open" and "save": a GtkFileChooserNative (the desktop's own dialog
// through the portal where there is one), answered when it closes. The
// texts come from the app, translated; GTK names the buttons.
static void dialogs_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                            gpointer user_data) {
  GtkWindow* window = MY_APPLICATION(user_data)->window;
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  const bool open = strcmp(method, "open") == 0;
  if (!open && strcmp(method, "save") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  GtkFileChooserNative* dialog = gtk_file_chooser_native_new(
      get_string(args, "title"), window,
      open ? GTK_FILE_CHOOSER_ACTION_OPEN : GTK_FILE_CHOOSER_ACTION_SAVE,
      nullptr, nullptr);
  GtkFileChooser* chooser = GTK_FILE_CHOOSER(dialog);
  gtk_native_dialog_set_modal(GTK_NATIVE_DIALOG(dialog), TRUE);
  GtkFileFilter* all = gtk_file_filter_new();
  gtk_file_filter_set_name(all, get_string(args, "all_files"));
  gtk_file_filter_add_pattern(all, "*");
  gtk_file_chooser_add_filter(chooser, all);
  const gchar* folder = get_string(args, "folder");
  if (folder[0] != '\0') gtk_file_chooser_set_current_folder(chooser, folder);
  if (open) {
    gtk_file_chooser_set_select_multiple(chooser, TRUE);
  } else {
    gtk_file_chooser_set_do_overwrite_confirmation(chooser, TRUE);
    const gchar* name = get_string(args, "name");
    if (name[0] != '\0') gtk_file_chooser_set_current_name(chooser, name);
  }
  g_signal_connect(dialog, "response", G_CALLBACK(dialog_response_cb),
                   g_object_ref(call));
  gtk_native_dialog_show(GTK_NATIVE_DIALOG(dialog));
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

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

  gtk_window_set_title(window, "aued");
  self->window = window;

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

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->window_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "aued/window",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->window_channel,
                                            window_call_cb, self, nullptr);
  self->dialogs_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), "aued/dialogs",
      FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->dialogs_channel,
                                            dialogs_call_cb, self, nullptr);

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
  g_clear_object(&self->window_channel);
  g_clear_object(&self->dialogs_channel);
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

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
