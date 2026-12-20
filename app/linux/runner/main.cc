#include "my_application.h"

static bool is_set(const char* name) {
  const gchar* value = g_getenv(name);
  return value != nullptr && value[0] != '\0';
}

// GTK 3 shows the desktop's own file dialogs (through the portal) only if
// asked to; without a portal it falls back to its own. Not over SSH: all of
// a user's logins may share one D-Bus, so the portal could open the dialog
// on another screen. A value the user has set is kept.
static void prefer_desktop_dialogs() {
  if (is_set("SSH_CONNECTION") || is_set("SSH_TTY")) return;
  g_setenv("GTK_USE_PORTAL", "1", FALSE);
}

int main(int argc, char** argv) {
  prefer_desktop_dialogs();  // Before GTK starts, which reads it.
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
