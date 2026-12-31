// Spaceherd's shared core. Events come as JSON objects with an "event" key:
//   layout {open}                  VS Code's side is shown or not
//   title {title}                  the window's title
//   hide                           nothing to show beside herdr
//   message {text, detail?, button?{label, link}}   a page instead of VS Code
//   show {key, machine, url}       bring the space's view forward; the first
//                                  time, create it with this URL
//   view_url {key, url}            the URL to load the view with from now on
//   close {key}                    destroy the space's view
//   open_file {key, target}        "/path:line:column" for VS Code's Quick Open
//   open_url {url}                 in the browser
//   notify {title, body, machine?, workspace?}   click: spaceherd_activate
//   badge {count}   bounce   code_command {installed, result}
//   update {status, version}       idle, checking, available, downloading or
//                                  ready, for the menu
//   update_message {text, detail, restart}   a dialog; with `restart`, one that
//                                  offers spaceherd_restart_to_update
//   quit                           the update is in place: end the app, and the
//                                  new version starts
//
// Every function may be called from any thread. Returned strings belong to the
// caller; NULL means nothing, or that it failed (which is logged).
#ifndef SPACEHERD_H
#define SPACEHERD_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct spaceherd_s *spaceherd_t;

// `wakeup` is called from any thread when there are events. It should only
// schedule a loop over spaceherd_next_event on the app's main thread.
// Runs the login shell once to read PATH, for up to 5 seconds.
spaceherd_t spaceherd_new(void (*wakeup)(void *userdata), void *userdata);
bool spaceherd_start(spaceherd_t);
// Ends the connections and waits for them. VS Code's servers keep running.
void spaceherd_free(spaceherd_t);
void spaceherd_string_free(char *);
char *spaceherd_next_event(spaceherd_t);

// The merged config.json, and the environment to run herdr with, as JSON.
char *spaceherd_config(spaceherd_t);
char *spaceherd_env(spaceherd_t);
// Top-level values of state.json, such as terminalWidth, as JSON.
char *spaceherd_state(spaceherd_t, const char *key);
void spaceherd_set_state(spaceherd_t, const char *key, const char *json);

// From the terminal: title, OSC 9 or 777, bell.
void spaceherd_title(spaceherd_t, const char *title);
void spaceherd_osc(spaceherd_t, uint32_t code, const char *payload);
void spaceherd_bell(spaceherd_t);
// Whether the app is the active one, for notifications.
void spaceherd_focus(spaceherd_t, bool focused);

void spaceherd_toggle_vscode(spaceherd_t);
void spaceherd_repin(spaceherd_t);
void spaceherd_open_link(spaceherd_t, const char *text);
void spaceherd_message_link(spaceherd_t, const char *link);
void spaceherd_view_closed(spaceherd_t, const char *key);
// A page of the space's view loaded: `from` is the URL the view was last given,
// `to` the page's. A folder opened in VS Code becomes the space's.
void spaceherd_view_moved(spaceherd_t, const char *key, const char *from, const char *to);
void spaceherd_activate(spaceherd_t, const char *machine, const char *workspace);
// The texts to paste for a drop of VS Code's "ResourceURLs" JSON, plain text, or
// local files: a JSON array, to paste one by one.
char *spaceherd_drop(spaceherd_t, const char *resources, const char *text, const char *const *files, size_t count);
// Adds or removes the `code` function in shell files on every machine.
void spaceherd_code_command(spaceherd_t, bool install);
// Looks for updates, as config.json says. `target` is what to replace and start
// again: the .app, or on Linux the program. `url` and `key` are for tests; NULL
// means spaceherd's own. On macOS, spaceherd_free installs one that is ready.
void spaceherd_start_updates(spaceherd_t, const char *version, const char *target, const char *url, const char *key);
void spaceherd_check_updates(spaceherd_t);
void spaceherd_restart_to_update(spaceherd_t);
// The bytes that start a search in herdr.
char *spaceherd_find_sequence(spaceherd_t);
// `code` is the physical key as in the DOM's KeyboardEvent.code.
bool spaceherd_forwards_to_vscode(const char *code, bool ctrl, bool alt, bool shift, bool cmd);
// The URL or path under cell (x, y) of the terminal, for spaceherd_open_link;
// NULL if there is none. `read_row` fills in the first character of each cell
// of a row (0: never drawn) and returns false if there is no such row.
char *spaceherd_link_at(bool (*read_row)(void *context, uint32_t y, uint32_t *cells), void *context,
                        uint32_t cols, uint32_t rows, uint32_t x, uint32_t y);

#endif
