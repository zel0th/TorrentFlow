#ifndef TORRENTFLOW_BRIDGE_H
#define TORRENTFLOW_BRIDGE_H
#ifdef __cplusplus
extern "C" {
#endif
typedef void *TFEngine;
TFEngine tf_create(const char *state_directory, const char *draft_directory);
// Apply current limits before resuming persisted work; same startup-only routing guard.
TFEngine tf_create_with_workload(const char *state_directory, const char *draft_directory,
                                 const char *proxy_host, int proxy_port, const char *interface_name,
                                 const char *signature, int interface_enabled, int port,
                                 int down_kib, int up_kib, int downloads, int seeds,
                                 int dht, int lsd, int mapping, int encryption);
// Startup-only to prevent restored torrents from making a direct attempt first.
TFEngine tf_create_with_proxy(const char *state_directory, const char *draft_directory, const char *host, int port);
// Selected interface and its locally confirmed address signature are startup-only.
TFEngine tf_create_with_interface(const char *state_directory, const char *draft_directory,
                                  const char *name, const char *signature, int port);
// Read only local adapter addresses; no network requests.
char *tf_network_interfaces(void);
// Run the local interface guard on the serial engine queue; no UI or network probes.
void tf_poll_network(TFEngine engine);
void tf_destroy(TFEngine engine);
const char *tf_version(void);
char *tf_stage(TFEngine engine, const char *source);
char *tf_snapshot(TFEngine engine);
char *tf_snapshot_scoped(TFEngine engine, const char *selected_identifier);
char *tf_details(TFEngine engine, const char *identifier);
char *tf_details_filtered(TFEngine engine, const char *identifier, int include_peers, int include_logs);
char *tf_clear_logs(TFEngine engine, const char *identifier);
// Start mode: 0 manual pause, 1 manual run, 2 managed download queue.
char *tf_commit(TFEngine engine, const char *identifier, const char *destination,
                const int *priorities, int count, int start);
char *tf_commit_with_names(TFEngine engine, const char *identifier, const char *destination,
                const int *priorities, int count, int start, const char *json_names);
char *tf_add_trackers(TFEngine engine, const char *identifier, const char *json_urls);
char *tf_set_file_priority(TFEngine engine, const char *identifier, int index, int priority);
char *tf_command(TFEngine engine, const char *identifier, const char *command);
char *tf_priorities(TFEngine engine, const char *identifier, const int *priorities, int count);
char *tf_configure(TFEngine engine, const char *json);
char *tf_save(TFEngine engine);
char *tf_note(TFEngine engine, const char *message, const char *level);
void tf_free(char *string);
#ifdef __cplusplus
}
#endif
#endif
