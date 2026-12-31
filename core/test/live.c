// Runs the core through its C interface: events go to stdout, one per line,
// and commands come from stdin ("title host: space", "toggle", "quit", …).
#include "spaceherd.h"
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int wake[2];
static void wakeup(void *userdata) { (void)userdata; if (write(wake[1], "x", 1) < 0) perror("write"); }

static void print(char *s) { if (s) puts(s); spaceherd_string_free(s); fflush(stdout); }

int main(void) {
  if (pipe(wake)) return 1;
  spaceherd_t s = spaceherd_new(wakeup, NULL);
  if (!s || !spaceherd_start(s)) return 1;
  char line[4096];
  setvbuf(stdin, NULL, _IONBF, 0);
  struct pollfd fds[2] = {{.fd = wake[0], .events = POLLIN}, {.fd = 0, .events = POLLIN}};
  while (poll(fds, 2, -1) > 0) {
    if (fds[0].revents) {
      char buf[64];
      if (read(wake[0], buf, sizeof buf) < 0) return 1;
      for (char *e; (e = spaceherd_next_event(s));) print(e);
    }
    if (!fds[1].revents) continue;
    if (!fgets(line, sizeof line, stdin)) break;
    line[strcspn(line, "\n")] = 0;
    char *arg = strchr(line, ' ');
    if (arg) *arg++ = 0; else arg = "";
    if (!strcmp(line, "title")) spaceherd_title(s, arg);
    else if (!strcmp(line, "toggle")) spaceherd_toggle_vscode(s);
    else if (!strcmp(line, "repin")) spaceherd_repin(s);
    else if (!strcmp(line, "link")) spaceherd_open_link(s, arg);
    else if (!strcmp(line, "message_link")) spaceherd_message_link(s, arg);
    else if (!strcmp(line, "view_closed")) spaceherd_view_closed(s, arg);
    else if (!strcmp(line, "view_moved")) {
      const char *key = strtok(arg, " "), *from = strtok(NULL, " "), *to = strtok(NULL, " ");
      if (key && from && to) spaceherd_view_moved(s, key, from, to);
    }
    else if (!strcmp(line, "code_command")) spaceherd_code_command(s, !strcmp(arg, "install"));
    else if (!strcmp(line, "osc")) spaceherd_osc(s, 9, arg);
    else if (!strcmp(line, "focus")) spaceherd_focus(s, !strcmp(arg, "1"));
    else if (!strcmp(line, "drop")) { const char *f[] = {arg}; print(spaceherd_drop(s, NULL, NULL, f, 1)); }
    else if (!strcmp(line, "config")) print(spaceherd_config(s));
    else if (!strcmp(line, "env")) print(spaceherd_env(s));
    else if (!strcmp(line, "updates")) spaceherd_start_updates(s, "1.2.0", arg, getenv("UPDATE_URL"), getenv("UPDATE_KEY"));
    else if (!strcmp(line, "check")) spaceherd_check_updates(s);
    else if (!strcmp(line, "restart")) spaceherd_restart_to_update(s);
    else if (!strcmp(line, "quit")) break;
  }
  spaceherd_free(s);
  puts("{\"event\":\"freed\"}");
  return 0;
}
