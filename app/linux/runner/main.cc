#include "my_application.h"

int main(int argc, char **argv) {
  // Prefer Wayland, fall back to X11, and preserve explicit user settings.
  g_setenv("GDK_BACKEND", "wayland,x11", FALSE);

  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
