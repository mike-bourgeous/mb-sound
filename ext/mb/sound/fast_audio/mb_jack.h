/*
 * One JACK client per process for MB::Sound's JACK audio and MIDI, with
 * ports added and removed at any time (like the old JackFFI), so every
 * output, input, and MIDI port of a script is on one JACK (and PipeWire)
 * node.  libjack is loaded at run time, so no JACK headers are needed to
 * build, and the system's libjack is used (e.g. PipeWire's through
 * pipewire-jack's ld.so config).
 *
 * Users attach "units": a set of ports plus a process function that the
 * client's process callback runs every cycle on JACK's realtime thread.  The
 * list of attached units is an immutable snapshot swapped atomically; after
 * a swap, mb_jack_detach waits until no process cycle can still be using the
 * old list, so a detached unit may be freed.
 *
 * (C)2026 Mike Bourgeous
 */
#ifndef MB_JACK_H
#define MB_JACK_H

#include <stdint.h>
#include <stddef.h>

#define MB_JACK_MAX_PORTS 64
#define MB_JACK_MAX_UNITS 128

// Port flags (as in JACK's types.h)
#define MB_JACK_PORT_IS_INPUT 0x1
#define MB_JACK_PORT_IS_OUTPUT 0x2
#define MB_JACK_PORT_IS_PHYSICAL 0x4

// mb_jack_unit.port_kinds bits
#define MB_JACK_KIND_MIDI 0x1
#define MB_JACK_KIND_OUTPUT 0x2

// Connections remembered for a reconnect (see mb_jack_remembered), and the
// longest full port name kept (JACK's own limit is 320 bytes with the
// terminator: a 64-byte client name, ':', and a 256-byte port name)
#define MB_JACK_MAX_MEMORY 256
#define MB_JACK_NAME_MAX 336

#define MB_JACK_AUDIO_TYPE "32 bit float mono audio"
#define MB_JACK_MIDI_TYPE "8 bit raw midi"

struct mb_jack_unit;

// A connection of one of the client's ports (see mb_jack_remembered): the
// port's name without the client prefix, the other port's full name, and
// whether ours is the output (the connection's source).
struct mb_jack_connection {
	char ours[MB_JACK_NAME_MAX];
	char other[MB_JACK_NAME_MAX];
	int ours_output;
};

// Called on JACK's realtime thread for every cycle while attached: no
// allocation, no blocking, no Ruby.
typedef void (*mb_jack_process_fn)(struct mb_jack_unit *unit, uint32_t nframes);

// Called (from a JACK thread) if the server shuts down or drops the client.
typedef void (*mb_jack_shutdown_fn)(struct mb_jack_unit *unit);

struct mb_jack_unit {
	mb_jack_process_fn process;
	mb_jack_shutdown_fn shutdown;
	void *user;

	void *ports[MB_JACK_MAX_PORTS];
	uint8_t port_kinds[MB_JACK_MAX_PORTS]; // MB_JACK_KIND_* bits, set by mb_jack_register
	int port_count;
	int attached;

	// Set before attaching: the unit runs before the units without it in
	// every cycle (playbacks, so timed MIDI output sees the cycle's pull;
	// see mb_jack_unit_running)
	int early;
};

// Loads libjack; returns 0 on success.
int mb_jack_load(void);

// True if a JACK server accepts a client (opens and closes one without
// starting a server, with libjack's messages silenced).
int mb_jack_probe(void);

// Opens the shared client named +name+ if it isn't open yet (in this
// process).  Returns NULL on success, else a static error message.
const char *mb_jack_open(const char *name);

// Like mb_jack_open, but tries once, without mb_jack_open's few seconds of
// retries for a server that answered before (a reconnect's background
// thread retries on its own, without holding up the process).
const char *mb_jack_open_once(const char *name);

// True if the shared client was open in this process and the server
// shut down or dropped it (mb_jack_close forgets it).
int mb_jack_lost(void);

// How many times the shared client has opened in this process: ports
// registered under an earlier count are gone (the server dropped that
// client, or it closed).
size_t mb_jack_generation(void);

// Copies up to +max+ remembered connections of the client's ports into
// +out+ and returns how many there are: every connection the server
// announced (the client's port connect callback) while the client was
// connected, made by this process or anyone else, frozen when the client
// is lost (so a reconnect can make them again), cleared when the client
// closes on purpose.  Empty if libjack lacks jack_set_port_connect_callback.
int mb_jack_remembered(struct mb_jack_connection *out, int max);

// Forgets the remembered connection of our port +ours+ (no client prefix)
// to +other+ (a full name), every one of +ours+ if +other+ is NULL, or
// every one if +ours+ is NULL.
void mb_jack_forget(const char *ours, const char *other);

// How many changes of the server's graph the client was told about: ports
// registered or unregistered (anyone's), connections of our ports made or
// removed, the client lost (reconnect-3; counted on JACK's notification
// threads).
size_t mb_jack_graph_changes(void);

// Waits up to +seconds+ until mb_jack_graph_changes differs from +since+ (or
// mb_jack_wake_graph is called), returning the count.  Blocks: call without
// Ruby's GVL.
size_t mb_jack_wait_graph(size_t since, double seconds);

// Wakes the threads in mb_jack_wait_graph (an unblocking function).
void mb_jack_wake_graph(void);

// True if the shared client is open in this process and the server hasn't
// dropped it.
int mb_jack_is_open(void);

// Detaches every unit and closes the client.
void mb_jack_close(void);

// The open client's name (copied into +name+, +size+ bytes), sample rate,
// and period, all read after one check that it is open: 0, or -1 (and
// nothing written) if it isn't.  One check, so a server going away between
// two reads can't leave one of them NULL (see mb_jack.c).
int mb_jack_client_info(char *name, size_t size, uint32_t *rate, uint32_t *period);
size_t mb_jack_cycles(void);
// Asks the server for +frames+ per cycle (jack_set_buffer_size).  Under
// PipeWire's libjack (pipewire-jack, by default) that sets
// node.force-quantum on this client's node alone, and 0 takes it back; a
// real jackd changes the period of every client.  Returns 0 on success, -1
// if the client isn't open or libjack lacks the call, else libjack's error.
int mb_jack_set_buffer_size(uint32_t frames);
// How many times the server announced a new buffer size (the client's
// buffer size callback, run on a JACK thread that isn't the process
// thread; counted since the process started, so a change shows as a new
// count).
size_t mb_jack_period_changes(void);
// Cycles the server skipped or repeated for this client (asynchronous
// servers, when the client was late; see mb_jack.c), since it opened.
size_t mb_jack_cycles_skipped(void);
size_t mb_jack_cycles_repeated(void);
// For specs: sleep +microseconds+ at the start of every +every+-th process
// callback (0 microseconds stops; +every+ must be at least 1).
void mb_jack_stall(unsigned microseconds, unsigned every);
// For specs: sleep +microseconds+ in the shutdown callback after each
// attached unit's shutdown call (0 stops; opening a client clears it).
void mb_jack_stall_shutdown(unsigned microseconds);
// For specs: mb_jack_frame_log_start clears the log and starts recording,
// for each process callback (up to MB_JACK_FRAME_LOG_MAX), the frame time it
// read at its start and the one after its units ran; mb_jack_frame_log_stop
// stops, points +frames+ at the log, and returns how many pairs it holds
// (valid until the next start or client open; start it while it is off,
// since a callback running at the stop may still add one past the count).
#define MB_JACK_FRAME_LOG_MAX 65536
void mb_jack_frame_log_start(void);
size_t mb_jack_frame_log_stop(const uint32_t (**frames)[2]);

// Registers +count+ ports named +names+ on the shared client for +unit+
// (audio or MIDI, +output+ or input).  Returns NULL or an error message;
// on error no ports stay registered.
const char *mb_jack_register(struct mb_jack_unit *unit, const char **names, int count, int midi, int output);

// Starts and stops calling +unit+'s process function.  mb_jack_detach waits
// until the process thread is done with the unit, and releases its ports:
// disconnected and renamed as spares for the next mb_jack_register, and
// unregistered once no unit holds ports (libjack can't unregister ports of
// an active client safely; see mb_jack.c).
void mb_jack_attach(struct mb_jack_unit *unit);
void mb_jack_detach(struct mb_jack_unit *unit);

// For process functions
//
// mb_jack_unit_running: true if +unit+ is in this cycle's list of attached
// units, so it stays valid until the cycle ends (mb_jack_detach waits for
// it).  A process function may then read another unit's state, e.g. a
// playback that a MIDI output follows, without that unit being freed under
// it.  Compares addresses only, so +unit+ may point at freed memory.
int mb_jack_unit_running(const struct mb_jack_unit *unit);
void *mb_jack_port_buffer(void *port, uint32_t nframes);
uint32_t mb_jack_last_frame_time(void);
uint32_t mb_jack_midi_count(void *buffer);
int mb_jack_midi_get(void *buffer, uint32_t index, uint32_t *time, const uint8_t **data, size_t *size);
void mb_jack_midi_clear(void *buffer);
int mb_jack_midi_write(void *buffer, uint32_t time, const uint8_t *data, size_t size);
// The largest event that fits in a MIDI port buffer now (all of it, right
// after mb_jack_midi_clear).
size_t mb_jack_midi_max_event_size(void *buffer);

// The server's estimate of the current frame time (any thread; the shared
// client must be open).
uint32_t mb_jack_frame_time(void);

// Port names and connections (not for the process thread).  Lists are
// NULL-terminated and freed with mb_jack_free_list.
const char *mb_jack_port_name(void *port);
const char **mb_jack_get_ports(const char *pattern, const char *type, unsigned long flags);
const char **mb_jack_port_connections(void *port);
const char **mb_jack_connections_by_name(const char *name);
void mb_jack_free_list(const char **list);
int mb_jack_connect(const char *source, const char *destination);
int mb_jack_disconnect(const char *source, const char *destination);

#endif
