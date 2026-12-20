/*
 * Sound card output through miniaudio (https://miniaud.io) for
 * MB::Sound::DeviceOutput.
 *
 * Ruby writes audio into a lock-free single-producer, single-consumer ring
 * buffer, and miniaudio's device thread reads it from a C callback.  The
 * callback never touches Ruby objects, never takes the GVL, never allocates,
 * and never blocks (it only try-locks to wake the writer), so garbage
 * collection or a busy Ruby thread can't stall the sound card; the ring
 * absorbs them.  Ruby keeps the GVL while there is room in the ring; a write
 * that doesn't fit queues what fits and releases the GVL only to wait until
 * the rest does (one round trip per write), so the device clock paces the
 * writer one write at a time and the queue stays near full.
 *
 * A mono writer is fanned out to every device channel in C.
 *
 * (C)2026 Mike Bourgeous
 */
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
// (pthread/qos.h for mb_thread_sched.h)
#define _DARWIN_C_SOURCE 1
#endif

#include <stdatomic.h>
#include <pthread.h>
#include <fcntl.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>
#include <errno.h>
#include <unistd.h>
#include <math.h>
#include <stdio.h>

#include <samplerate.h>

#include <ruby.h>
#include <ruby/thread.h>
#include <ruby/encoding.h>

// (after ruby.h, for mb_sched_to_ruby)
#include "mb_thread_sched.h"

#include "numo/narray.h"

#include "mb_miniaudio.h"
#include "mb_jack.h"
#include "mb_conceal.h"
#include "mb_midi_timed.h"
#include "mb_midi_read.h"

#define MAX_CHANNELS 64
#define MAX_BACKENDS 16

// Device callbacks between reads of the device thread's scheduling (see
// note_audio_sched; about 2.7 s at 128 frames)
#define AUDIO_SCHED_EVERY 1024

// How long the writer sleeps at most before checking the ring again, in case
// the callback's try-lock wakeup was missed.
#define WAIT_TIMEOUT_NS 5000000

// How long a miniaudio playback's writer waits without the device pulling
// before the device counts as stopped (see wait_for_space;
// Playback#stall_timeout=).
#define PB_STALL_NS 5000000000LL

static VALUE cError;

// The shared result of a JACK MIDI #read that found nothing (frozen: an
// idle poll allocates nothing; see jack_midi_read).
static VALUE jack_midi_empty_read;

static const struct {
	const char *name;
	ma_backend backend;
} backend_names[] = {
	{ "coreaudio", ma_backend_coreaudio },
	{ "pulseaudio", ma_backend_pulseaudio },
	{ "alsa", ma_backend_alsa },
	{ "jack", ma_backend_jack },
	{ "null", ma_backend_null },
	{ "wasapi", ma_backend_wasapi },
	{ "dsound", ma_backend_dsound },
	{ "winmm", ma_backend_winmm },
	{ "sndio", ma_backend_sndio },
	{ "audio4", ma_backend_audio4 },
	{ "oss", ma_backend_oss },
};

static VALUE backend_to_sym(ma_backend backend)
{
	for (size_t i = 0; i < sizeof(backend_names) / sizeof(backend_names[0]); i++) {
		if (backend_names[i].backend == backend) {
			return ID2SYM(rb_intern(backend_names[i].name));
		}
	}

	return Qnil;
}

// Fills +list+ from a Ruby Array of backend Symbols or Strings (e.g.
// [:jack, :pulseaudio]), in order of preference.  Returns the number of
// backends, or 0 for nil (miniaudio's default order).
static ma_uint32 parse_backends(VALUE backends, ma_backend *list)
{
	if (NIL_P(backends)) {
		return 0;
	}

	Check_Type(backends, T_ARRAY);
	long count = RARRAY_LEN(backends);
	if (count > MAX_BACKENDS) {
		rb_raise(rb_eArgError, "Too many backends (%ld > %d)", count, MAX_BACKENDS);
	}

	for (long i = 0; i < count; i++) {
		VALUE name = rb_funcall(rb_ary_entry(backends, i), rb_intern("to_s"), 0);
		const char *cname = StringValueCStr(name);
		int found = 0;

		for (size_t j = 0; j < sizeof(backend_names) / sizeof(backend_names[0]); j++) {
			if (strcmp(cname, backend_names[j].name) == 0) {
				list[i] = backend_names[j].backend;
				found = 1;
				break;
			}
		}

		if (!found) {
			rb_raise(rb_eArgError, "Unknown audio backend: %s", cname);
		}
	}

	return (ma_uint32)count;
}

// Initializes +context+ with the given backends (see parse_backends), raising
// on failure.  miniaudio never starts a JACK server (tryStartServer is off),
// so a JACK backend is only used when jackd or pipewire-jack is running.
static void init_context(ma_context *context, VALUE backends, const char *client_name)
{
	ma_backend list[MAX_BACKENDS];
	ma_uint32 count = parse_backends(backends, list);

	ma_context_config config = ma_context_config_init();
	config.jack.pClientName = client_name;
	config.jack.tryStartServer = MA_FALSE;
	// The PulseAudio client (and PipeWire node) name; else libpulse uses the
	// process name ("ruby").  miniaudio copies it.
	config.pulse.pApplicationName = client_name;

	ma_result result = ma_context_init(count ? list : NULL, count, &config, context);
	if (result != MA_SUCCESS) {
		rb_raise(cError, "Could not start any audio backend: %s", ma_result_description(result));
	}
}

static VALUE device_info_list(ma_device_info *infos, ma_uint32 count)
{
	VALUE list = rb_ary_new_capa(count);

	for (ma_uint32 i = 0; i < count; i++) {
		VALUE h = rb_hash_new();
		rb_hash_aset(h, ID2SYM(rb_intern("index")), UINT2NUM(i));
		rb_hash_aset(h, ID2SYM(rb_intern("name")), rb_utf8_str_new_cstr(infos[i].name));
		rb_hash_aset(h, ID2SYM(rb_intern("default")), infos[i].isDefault ? Qtrue : Qfalse);
		rb_ary_push(list, h);
	}

	return list;
}

struct device_list_args {
	ma_context *context;
	VALUE result;
};

static VALUE device_list_body(VALUE arg)
{
	struct device_list_args *a = (struct device_list_args *)arg;
	ma_device_info *playback, *capture;
	ma_uint32 playback_count, capture_count;

	ma_result result = ma_context_get_devices(a->context, &playback, &playback_count, &capture, &capture_count);
	if (result != MA_SUCCESS) {
		rb_raise(cError, "Could not list audio devices: %s", ma_result_description(result));
	}

	a->result = rb_hash_new();
	rb_hash_aset(a->result, ID2SYM(rb_intern("backend")), backend_to_sym(a->context->backend));
	rb_hash_aset(a->result, ID2SYM(rb_intern("playback")), device_info_list(playback, playback_count));
	rb_hash_aset(a->result, ID2SYM(rb_intern("capture")), device_info_list(capture, capture_count));

	return Qnil;
}

static VALUE device_list_ensure(VALUE arg)
{
	ma_context_uninit(((struct device_list_args *)arg)->context);
	return Qnil;
}

/*
 * call-seq:
 *   MB::Sound::FastAudio.devices(backends, client_name) -> { backend:, playback: [...], capture: [...] }
 *
 * Lists the devices of the first backend in +backends+ (an Array of Symbols,
 * or nil for miniaudio's default order) that starts.  Each device is a Hash
 * with :index (for Playback.new), :name, and :default.
 */
static VALUE ruby_devices(VALUE self, VALUE backends, VALUE client_name)
{
	ma_context context;
	init_context(&context, backends, StringValueCStr(client_name));

	struct device_list_args args = { &context, Qnil };
	rb_ensure(device_list_body, (VALUE)&args, device_list_ensure, (VALUE)&args);

	return args.result;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_server? -> true or false
 *
 * True if a JACK server (jackd, or PipeWire through pipewire-jack) accepts
 * a client, checked by opening and closing one without starting a server
 * (~5 ms; true right away if the shared JACK client is open).  libjack is
 * loaded at run time, and its connection errors are silenced during the
 * check.  False if libjack can't be loaded.
 */
static VALUE ruby_jack_server(VALUE self)
{
	return mb_jack_probe() ? Qtrue : Qfalse;
}

/*
 * call-seq:
 *   MB::Sound::FastAudio.boost_thread_priority(rt_priority = 0, nice = 0, period = nil) -> String
 *
 * Asks the OS to schedule the calling thread like audio work, so the
 * Session's render thread keeps up when the machine is busy, and returns
 * what the thread got (mb_thread_sched.h, shared with the latency probe
 * and GVLYield's kicker).
 *
 * On macOS a positive +period+ (seconds: how often the thread's work
 * arrives) asks for the time-constraint policy, the realtime band (no
 * privileges needed): computation half the period (at most 50 ms),
 * constraint the period, preemptible.  Without a period, or if the kernel
 * refuses, the thread gets the user-interactive QoS class (not realtime):
 * "time-constraint (period 5.33 ms, computation 2.67 ms, constraint 5.33
 * ms)", "QoS user-interactive", or "QoS user-interactive (time-constraint
 * refused: kern_return_t 4)".  +rt_priority+ and +nice+ are ignored.
 *
 * On Linux, a positive +rt_priority+ asks for SCHED_FIFO at that priority
 * (with SCHED_RESET_ON_FORK, so threads and processes the thread starts
 * don't inherit it), and if that is refused (RLIMIT_RTPRIO without
 * CAP_SYS_NICE) a nonzero +nice+ asks for that nice value: "SCHED_FIFO
 * 40", "nice -10 (SCHED_FIFO 40: Operation not permitted)", or "normal
 * (...)" with the reasons.  +period+ is ignored.
 *
 * Each Ruby thread is its own OS thread, so call it from the thread to
 * boost (see MB::Sound::RenderPriority).
 */
static VALUE ruby_boost_thread_priority(int argc, VALUE *argv, VALUE self)
{
	VALUE rt, nice, period;
	rb_scan_args(argc, argv, "03", &rt, &nice, &period);
	int rt_priority = NIL_P(rt) ? 0 : NUM2INT(rt);
	int nice_value = NIL_P(nice) ? 0 : NUM2INT(nice);
	double period_s = NIL_P(period) ? 0.0 : NUM2DBL(period);
	if (rt_priority < 0 || rt_priority > 99) {
		rb_raise(rb_eArgError, "rt_priority must be 0 to 99 (got %d)", rt_priority);
	}
	if (nice_value < -20 || nice_value > 19) {
		rb_raise(rb_eArgError, "nice must be -20 to 19 (got %d)", nice_value);
	}
	if (!(period_s >= 0.0 && period_s <= 1.0)) {
		rb_raise(rb_eArgError, "period must be 0 to 1 second (got %f)", period_s);
	}

	char got[192];
#ifdef __APPLE__
	if (period_s > 0.0) {
		mb_sched_time_constraint_self((int64_t)(period_s * 1e9 + 0.5), got, sizeof(got));
	} else {
		mb_sched_qos_self(NULL, got, sizeof(got));
	}
#else
	mb_sched_boost_self(rt_priority, nice_value, got, sizeof(got));
#endif
	return rb_str_new_cstr(got);
}

/*
 * call-seq: MB::Sound::FastAudio.thread_scheduling -> [policy, value] or nil
 *
 * The calling thread's scheduling: on Linux [:fifo, 40], [:rr, 10], or
 * [:other, nice] (also :batch, :idle); on macOS [:time_constraint,
 * constraint_us] in the time-constraint policy, else [:qos, class]
 * (:user_interactive, :default, ...).  nil if it can't be read.  For
 * specs and reports of what FastAudio.boost_thread_priority did.
 */
static VALUE ruby_thread_scheduling(VALUE self)
{
	return mb_sched_to_ruby(mb_sched_read_self());
}

// Converts a NULL-terminated JACK name list to an Array and frees it.
static VALUE jack_list_to_array(const char **list)
{
	VALUE result = rb_ary_new();
	if (list != NULL) {
		for (size_t i = 0; list[i] != NULL; i++) {
			rb_ary_push(result, rb_utf8_str_new_cstr(list[i]));
		}
		mb_jack_free_list(list);
	}
	return result;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_open(client_name, retry = true) -> nil
 *
 * Opens the process's shared JACK client (see Playback.new's +jack_ports+)
 * if it isn't open, raising FastAudio::Error if no JACK server answers.
 * A server that answered before in this process gets a few seconds to
 * answer again, unless +retry+ is false (one attempt: a reconnect's
 * background thread, which retries on its own).
 */
static VALUE ruby_jack_open(int argc, VALUE *argv, VALUE self)
{
	VALUE name, retry;
	rb_scan_args(argc, argv, "11", &name, &retry);
	const char *cname = StringValueCStr(name);
	const char *error = (argc < 2 || RTEST(retry)) ? mb_jack_open(cname) : mb_jack_open_once(cname);
	RB_GC_GUARD(name);
	if (error != NULL) {
		rb_raise(cError, "%s", error);
	}
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_info -> Hash or nil
 *
 * The shared JACK client's :client_name, :sample_rate, :buffer_size,
 * :cycles (process cycles run), :skipped_cycles and :repeated_cycles (server
 * cycles this client missed or was called twice for, when an asynchronous
 * server found it late), or nil if it isn't open.
 */
/*
 * call-seq: MB::Sound::FastAudio.jack_frame_time -> Integer or nil
 *
 * The JACK server's estimate of the current frame time (32 bits, wrapping;
 * jack_frame_time), or nil if the shared client isn't open.  For timing
 * JACK MIDI against a clock other than a JACK playback's.
 */
static VALUE ruby_jack_frame_time(VALUE self)
{
	return mb_jack_is_open() ? UINT2NUM(mb_jack_frame_time()) : Qnil;
}

static VALUE ruby_jack_info(VALUE self)
{
	char name[256];
	uint32_t rate, period;
	if (mb_jack_client_info(name, sizeof(name), &rate, &period) != 0) {
		return Qnil;
	}

	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("client_name")), rb_utf8_str_new_cstr(name));
	rb_hash_aset(h, ID2SYM(rb_intern("sample_rate")), UINT2NUM(rate));
	rb_hash_aset(h, ID2SYM(rb_intern("buffer_size")), UINT2NUM(period));
	rb_hash_aset(h, ID2SYM(rb_intern("cycles")), SIZET2NUM(mb_jack_cycles()));
	rb_hash_aset(h, ID2SYM(rb_intern("skipped_cycles")), SIZET2NUM(mb_jack_cycles_skipped()));
	rb_hash_aset(h, ID2SYM(rb_intern("repeated_cycles")), SIZET2NUM(mb_jack_cycles_repeated()));
	rb_hash_aset(h, ID2SYM(rb_intern("period_changes")), SIZET2NUM(mb_jack_period_changes()));
	return h;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_set_buffer_size(frames) -> Integer
 *
 * Asks the JACK server for +frames+ per cycle (jack_set_buffer_size) and
 * returns libjack's result (0 on success; -1 if the shared client isn't
 * open or libjack lacks the call).  Under PipeWire's libjack this forces
 * the quantum for the shared client's node only (node.force-quantum, while
 * the client is active; 0 takes the force back), unless the user's
 * jack.conf sets jack.global-buffer-size, which makes it the global
 * clock.force-quantum setting; on a real jackd it changes every client's
 * period.  MB::Sound::Jack.ask_period decides when to call it.
 */
static VALUE ruby_jack_set_buffer_size(VALUE self, VALUE frames)
{
	(void)self;
	return INT2NUM(mb_jack_set_buffer_size(NUM2UINT(frames)));
}

/*
 * call-seq: MB::Sound::FastAudio.jack_period_changes -> Integer
 *
 * How many times a JACK server announced a new buffer size to the shared
 * client (its buffer size callback) since the process started; a new count
 * means the period changed (read the new one from .jack_info).  Allocates
 * nothing (DeviceOutput#write compares it).
 */
static VALUE ruby_jack_period_changes(VALUE self)
{
	(void)self;
	return SIZET2NUM(mb_jack_period_changes());
}

/*
 * call-seq: MB::Sound::FastAudio.jack_stall(microseconds, every) -> nil
 *
 * For specs: makes every +every+-th callback of the shared JACK client sleep
 * for +microseconds+ before it reads the frame time or runs any port (0
 * microseconds stops), like a process thread the system didn't schedule in
 * time.  An asynchronous server then skips and repeats cycles for the
 * client (see playback_jack_process).  Opening the client clears it; costs
 * one relaxed load per callback when off.
 */
static VALUE ruby_jack_stall(VALUE self, VALUE microseconds, VALUE every)
{
	(void)self;
	unsigned us = NUM2UINT(microseconds);
	unsigned n = NUM2UINT(every);
	if (us > 1000000 || n == 0) {
		rb_raise(rb_eArgError, "Stalls are up to a second, every 1 or more callbacks");
	}
	mb_jack_stall(us, n);
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_stall_shutdown(microseconds) -> nil
 *
 * For specs: makes the shared JACK client's shutdown callback (the server
 * went away) sleep for +microseconds+ after it tells each attached output,
 * input, or MIDI port, like a notification thread the system didn't
 * schedule, so a close on a Ruby thread can run in between (0 stops;
 * opening the client clears it).
 */
static VALUE ruby_jack_stall_shutdown(VALUE self, VALUE microseconds)
{
	(void)self;
	unsigned us = NUM2UINT(microseconds);
	if (us > 1000000) {
		rb_raise(rb_eArgError, "Stalls are up to a second");
	}
	mb_jack_stall_shutdown(us);
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_frame_log(true) -> nil
 *           MB::Sound::FastAudio.jack_frame_log(false) -> [[start, end], ...]
 *
 * For specs: true clears the log and starts recording, for each callback of
 * the shared JACK client (up to 65536), the frame time (jack_last_frame_time)
 * it read at its start and the one after its units ran; false stops and
 * returns them in order.  A repeated cycle appears twice and a skipped one
 * is missing, so two clients' logs tell which server cycles one missed and
 * the other ran; an end after the start means the server began the next
 * cycle during the callback, so its port buffers may have been read or
 * written after another client's next cycle.  Opening the client clears
 * it; costs one relaxed load per callback when off.
 */
static VALUE ruby_jack_frame_log(VALUE self, VALUE on)
{
	(void)self;
	if (RTEST(on)) {
		mb_jack_frame_log_start();
		return Qnil;
	}

	const uint32_t (*frames)[2];
	size_t count = mb_jack_frame_log_stop(&frames);
	VALUE list = rb_ary_new_capa((long)count);
	for (size_t i = 0; i < count; i++) {
		rb_ary_push(list, rb_assoc_new(UINT2NUM(frames[i][0]), UINT2NUM(frames[i][1])));
	}
	return list;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_close -> nil
 *
 * Closes the shared JACK client; its outputs and inputs stop.
 */
static VALUE ruby_jack_close(VALUE self)
{
	mb_jack_close();
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_lost? -> true or false
 *
 * True if the shared JACK client was open and its server shut down or
 * dropped it (until .jack_close or a reopen).  Its ports are gone: outputs
 * and inputs report #stopped?, and JACK MIDI ports raise.
 */
static VALUE ruby_jack_lost(VALUE self)
{
	(void)self;
	return mb_jack_lost() ? Qtrue : Qfalse;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_generation -> Integer
 *
 * How many times the shared JACK client has opened in this process: ports
 * opened under an earlier count are gone with the client they were on
 * (MB::Sound::Reconnector reopens them).
 */
static VALUE ruby_jack_generation(VALUE self)
{
	(void)self;
	return SIZET2NUM(mb_jack_generation());
}

/*
 * call-seq: MB::Sound::FastAudio.jack_graph_changes -> Integer
 *
 * How many changes of the JACK server's graph the shared client was told
 * about (reconnect-3): ports registered or unregistered (anyone's),
 * connections of the client's ports made or removed, the client lost.
 */
static VALUE ruby_jack_graph_changes(VALUE self)
{
	(void)self;
	return SIZET2NUM(mb_jack_graph_changes());
}

struct graph_wait {
	size_t since;
	double seconds;
	size_t result;
};

static void *wait_graph_without_gvl(void *arg)
{
	struct graph_wait *w = arg;
	w->result = mb_jack_wait_graph(w->since, w->seconds);
	return NULL;
}

static void unblock_graph_wait(void *arg)
{
	(void)arg;
	mb_jack_wake_graph();
}

/*
 * call-seq: MB::Sound::FastAudio.jack_wait_graph(since, seconds) -> Integer
 *
 * Waits (without the GVL) up to +seconds+ until .jack_graph_changes is no
 * longer +since+, returning the count (+since+ if nothing changed).  For
 * MB::Sound::Reconnector, which looks at the ports only when the server
 * says something changed (a sound card's ports appearing late).
 */
static VALUE ruby_jack_wait_graph(VALUE self, VALUE since, VALUE seconds)
{
	(void)self;
	struct graph_wait w = { NUM2SIZET(since), NUM2DBL(seconds), 0 };
	rb_thread_call_without_gvl(wait_graph_without_gvl, &w, unblock_graph_wait, NULL);
	return SIZET2NUM(w.result);
}

/*
 * call-seq: MB::Sound::FastAudio.jack_wake_graph -> nil
 *
 * Wakes a thread waiting in .jack_wait_graph (its next wait returns at once
 * if none waits).
 */
static VALUE ruby_jack_wake_graph(VALUE self)
{
	(void)self;
	mb_jack_wake_graph();
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_remembered -> [[ours, other, ours_output], ...]
 *
 * The connections of the shared client's ports as the server announced
 * them, made by this process or anyone else (qpwgraph, other clients):
 * our port's name without the client prefix, the other port's full name,
 * and true if ours is the output.  Frozen once the client is lost, so a
 * reconnect can make them again (MB::Sound::Reconnector); cleared when
 * the client closes on purpose.
 */
static VALUE ruby_jack_remembered(VALUE self)
{
	(void)self;
	struct mb_jack_connection *list = ALLOC_N(struct mb_jack_connection, MB_JACK_MAX_MEMORY);
	int n = mb_jack_remembered(list, MB_JACK_MAX_MEMORY);
	if (n > MB_JACK_MAX_MEMORY) {
		n = MB_JACK_MAX_MEMORY;
	}
	VALUE result = rb_ary_new_capa(n);
	for (int i = 0; i < n; i++) {
		rb_ary_push(result, rb_ary_new_from_args(3,
				rb_utf8_str_new_cstr(list[i].ours),
				rb_utf8_str_new_cstr(list[i].other),
				list[i].ours_output ? Qtrue : Qfalse));
	}
	xfree(list);
	return result;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_forget(ours = nil, other = nil) -> nil
 *
 * Forgets remembered connections (see .jack_remembered): our port +ours+'s
 * (its name without the client prefix) to +other+ (a full name), all of
 * +ours+'s without +other+, or every one without arguments.
 */
static VALUE ruby_jack_forget(int argc, VALUE *argv, VALUE self)
{
	VALUE ours, other;
	rb_scan_args(argc, argv, "02", &ours, &other);
	mb_jack_forget(NIL_P(ours) ? NULL : StringValueCStr(ours), NIL_P(other) ? NULL : StringValueCStr(other));
	RB_GC_GUARD(ours);
	RB_GC_GUARD(other);
	return Qnil;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_ports(pattern, midi, flags) -> [names]
 *
 * Names of the JACK ports matching +pattern+ (a regular expression String,
 * or nil for all), of MIDI type if +midi+ is true, audio if false, any if
 * nil, with all of +flags+ (JACK_PORT_IS_INPUT, _OUTPUT, _PHYSICAL).
 */
static VALUE ruby_jack_ports(VALUE self, VALUE pattern, VALUE midi, VALUE flags)
{
	const char *type = NIL_P(midi) ? NULL : RTEST(midi) ? MB_JACK_MIDI_TYPE : MB_JACK_AUDIO_TYPE;
	const char *cpattern = NIL_P(pattern) ? NULL : StringValueCStr(pattern);
	VALUE result = jack_list_to_array(mb_jack_get_ports(cpattern, type, NUM2ULONG(flags)));
	RB_GC_GUARD(pattern);
	return result;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_connect(source, destination) -> true or false
 *
 * Connects two JACK ports by full name; true on success or if they were
 * already connected.
 */
static VALUE ruby_jack_connect(VALUE self, VALUE source, VALUE destination)
{
	int result = mb_jack_connect(StringValueCStr(source), StringValueCStr(destination));
	RB_GC_GUARD(source);
	RB_GC_GUARD(destination);
	return result == 0 || result == EEXIST ? Qtrue : Qfalse;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_disconnect(source, destination) -> true or false
 */
static VALUE ruby_jack_disconnect(VALUE self, VALUE source, VALUE destination)
{
	int result = mb_jack_disconnect(StringValueCStr(source), StringValueCStr(destination));
	RB_GC_GUARD(source);
	RB_GC_GUARD(destination);
	return result == 0 ? Qtrue : Qfalse;
}

/*
 * call-seq: MB::Sound::FastAudio.jack_connections(port_name) -> [names]
 *
 * The full names of the ports connected to one of the shared client's
 * ports (or any port), by full name.
 */
static VALUE ruby_jack_connections(VALUE self, VALUE name)
{
	VALUE result = jack_list_to_array(mb_jack_connections_by_name(StringValueCStr(name)));
	RB_GC_GUARD(name);
	return result;
}
/*
 * call-seq:
 *   MB::Sound::FastAudio.enabled_backends -> [:pulseaudio, :alsa, :jack, :null]
 *
 * The backends miniaudio supports on this platform, in its default order of
 * preference (whether they can start depends on the system).
 */
static VALUE ruby_enabled_backends(VALUE self)
{
	ma_backend backends[MA_BACKEND_COUNT];
	size_t count;

	if (ma_get_enabled_backends(backends, MA_BACKEND_COUNT, &count) != MA_SUCCESS) {
		rb_raise(cError, "Could not list audio backends");
	}

	VALUE list = rb_ary_new();
	for (size_t i = 0; i < count; i++) {
		VALUE sym = backend_to_sym(backends[i]);
		if (!NIL_P(sym)) {
			rb_ary_push(list, sym);
		}
	}

	return list;
}


/* Devices ------------------------------------------------------------------ */

// What Ruby can ask about an open device, from miniaudio or from the shared
// JACK client.  +ready+ is set while the device or JACK ports are open.
struct dev_info {
	int ready;
	ma_uint32 rate;
	ma_uint32 period;
	ma_uint32 periods;
	char name[256];
	VALUE backend; // a Symbol (static, so not marked)
};

static void dev_info_from_miniaudio(struct dev_info *info, ma_device *device, int capture)
{
	info->ready = 1;
	info->rate = device->sampleRate;
	info->period = capture ? device->capture.internalPeriodSizeInFrames : device->playback.internalPeriodSizeInFrames;
	info->periods = capture ? device->capture.internalPeriods : device->playback.internalPeriods;
	snprintf(info->name, sizeof(info->name), "%s", capture ? device->capture.name : device->playback.name);
	info->backend = backend_to_sym(device->pContext->backend);
}

static void dev_info_from_jack(struct dev_info *info)
{
	info->ready = 1;
	uint32_t rate, period;
	if (mb_jack_client_info(info->name, sizeof(info->name), &rate, &period) != 0) {
		// (the server went away since the ports were registered: as before,
		// a rate and period of 0 and no name)
		rate = 0;
		period = 0;
		info->name[0] = '\0';
	}
	info->rate = rate;
	info->period = period;
	info->periods = 1;
	info->backend = ID2SYM(rb_intern("jack"));
}

// Registers +names+ (an Array of Strings) as ports of +unit+ on the shared
// JACK client named +client_name+ (opened if needed), raising on failure.
static void jack_register_ports(struct mb_jack_unit *unit, const char *client_name, VALUE names, int midi, int output)
{
	Check_Type(names, T_ARRAY);
	long count = RARRAY_LEN(names);
	if (count < 1 || count > MB_JACK_MAX_PORTS) {
		rb_raise(rb_eArgError, "Pass 1..%d JACK port names (got %ld)", MB_JACK_MAX_PORTS, count);
	}

	const char *error = mb_jack_open(client_name);
	if (error != NULL) {
		rb_raise(cError, "%s", error);
	}

	const char *cnames[MB_JACK_MAX_PORTS];
	for (long i = 0; i < count; i++) {
		VALUE name = rb_ary_entry(names, i);
		cnames[i] = StringValueCStr(name);
	}

	error = mb_jack_register(unit, cnames, (int)count, midi, output);
	RB_GC_GUARD(names);
	if (error != NULL) {
		rb_raise(cError, "%s", error);
	}
}

// The full names (client:port) of +unit+'s ports (one libjack can't name,
// as PipeWire's answers for a port object it has dropped, is left out:
// never a String made of NULL; segv-hunt-2).
static VALUE jack_port_names(struct mb_jack_unit *unit)
{
	VALUE list = rb_ary_new_capa(unit->port_count);
	for (int i = 0; i < unit->port_count; i++) {
		const char *name = mb_jack_port_name(unit->ports[i]);
		if (name != NULL) {
			rb_ary_push(list, rb_utf8_str_new_cstr(name));
		}
	}
	return list;
}

// Converts between interleaved scratch frames and JACK's per-port buffers,
// a chunk at a time, on JACK's thread (only one runs, so one scratch buffer
// serves every unit).
#define JACK_CHUNK 1024
static float jack_scratch[JACK_CHUNK * MB_JACK_MAX_PORTS];
#define PB_RUNS 16 // pulls recorded per cycle (periods up to 16384 frames)

// Numbers playbacks for the timed MIDI records queued for their rings
static _Atomic uint32_t playback_serials;


/* Playback ----------------------------------------------------------------- */

struct playback {
	// Ring buffer of interleaved frames with out_channels samples each.
	// Positions count frames since opening and only increase; the writer
	// owns write_pos and the device callback owns read_pos.
	float *data;
	size_t capacity; // frames, a power of two
	size_t queue_limit; // most frames the writer queues (sets the latency)
	size_t max_queue; // the largest #queue_limit= allowed (sizes the ring)
	int in_channels; // channels written from Ruby (1 is fanned out)
	int out_channels; // channels sent to miniaudio
	_Atomic size_t write_pos;
	_Atomic size_t read_pos;

	_Atomic size_t underruns; // times the device ran out of queued audio
	_Atomic size_t frames_played; // device clock in frames (including silence)
	_Atomic size_t max_callback; // most frames the device asked for at once
	int starving; // callback only: the last callback ran out of audio

	// The start (device thread only; see playback_primed): until the
	// queue first holds queue_limit frames, the writer marks the end of
	// its audio, or the device has waited queue_limit frames since audio
	// arrived (primed_wait), queued audio waits and the device plays
	// silence, so playback starts with a full queue instead of the first
	// buffer
	int priming;
	size_t primed_wait;

	// Underrun concealment (mb_conceal.h; device thread only after open),
	// its settings from Ruby, and counters copied out for #stats.
	// quiet_pos is the write position the writer marked as the end of its
	// audio (#end_stream; SIZE_MAX for none): a gap starting there is
	// intended, so it isn't concealed.
	struct mb_conceal conceal;
	struct mb_conceal_settings conceal_settings;
	_Atomic size_t quiet_pos;
	_Atomic size_t concealed_frames;
	_Atomic size_t concealed_gaps;
	int conceal_touched; // the pull changed real audio or filled a gap

	_Atomic int open;
	_Atomic int stopped; // miniaudio stopped the device (e.g. unplugged)
	_Atomic int stalled; // (with stopped) the device stopped pulling: see wait_for_space
	_Atomic int64_t stall_ns; // how long without a pull counts as a stall (miniaudio devices)
	_Atomic int hold_device; // (specs) the device callback plays silence without pulling
	pid_t pid; // the process that opened the device (it doesn't survive fork)

	// The device thread's scheduling (mb_sched_read_self, packed), read on
	// its first callback and every AUDIO_SCHED_EVERY after, so the render
	// thread can stay below it on Linux and `latency` can say what it is
	// (MB::Sound::RenderPriority); 0 until the first callback.  sched_calls is the device thread's own counter.
	_Atomic int audio_sched;
	unsigned sched_calls;

	// Only used for the writer to sleep while the ring is full.
	pthread_mutex_t lock;
	pthread_cond_t space;
	int interrupted;

	ma_context context;
	ma_device device;
	int context_ready;
	int device_ready;

	// The device, from miniaudio or the shared JACK client (see dev_info)
	struct dev_info info;
	int jack; // ports on the shared JACK client instead of a miniaudio device
	struct mb_jack_unit unit;

	// JACK only: where the next process cycle starts, published at the end
	// of each cycle: its frame time (this cycle's plus the period) and the
	// ring and device clock positions it reads from, so #jack_clock can map
	// JACK frame times (e.g. MIDI input) to ring frames.  A seqlock:
	// jack_seq is odd while the process thread writes, and 0 until the first
	// cycle.
	_Atomic unsigned jack_seq;
	_Atomic uint32_t jack_frame;
	_Atomic size_t jack_read_pos;
	_Atomic size_t jack_played;

	// JACK only: periods written again for a cycle the server ran twice
	// (see playback_jack_process), found by the latest cycle's frame time
	// and copied from the ring position it started at; jack_cycled is set
	// after the first cycle (process thread only)
	_Atomic size_t jack_repeated;
	int jack_cycled;
	uint32_t cycle_frame;
	size_t cycle_read_pos;

	// JACK only, for timed MIDI that follows this output (see
	// midi_ring_frame; process thread only): where the latest real cycle's
	// ring frames went in its port buffers, as runs of frames (one per
	// JACK_CHUNK pull that took any: offset in the cycle, ring position,
	// count), and whether the ring's queued frames could still wait after
	// that cycle (concealment landing on them after a gap, or a new
	// playback waiting for its start: playback_primed).  serial names
	// this playback to the MIDI records queued for its ring.
	uint32_t serial;
	int cycle_runs;
	uint32_t run_offset[PB_RUNS];
	size_t run_pos[PB_RUNS];
	size_t run_count[PB_RUNS];
	int cycle_holding;

	// Optional record of the first capture_frames frames played (for specs)
	float *capture;
	size_t capture_frames;
	_Atomic size_t capture_length;

	// The rate #write's audio is at.  When the device runs at another rate,
	// the writer resamples with libsamplerate (src is NULL otherwise), so
	// the ring and the callback only see device-rate frames.
	ma_uint32 input_rate;
	SRC_STATE *src;
	double src_ratio; // device rate / input rate

	// Writer scratch: interleaved input frames and resampled frames
	float *in_buf;
	size_t in_cap; // frames
	float *out_buf;
	size_t out_cap; // frames

	// Dropout trace (#trace_start; NULL until then; freed with the
	// playback): records of writes and underrun gaps for
	// MB::Sound::DropoutProbe, read by Ruby on another thread
	struct pb_trace *_Atomic trace;
};

/* Dropout trace ----------------------------------------------------------- */

// Instrumentation for MB::Sound::DropoutProbe (dropout-probe-1): while on,
// the writer (#write) and the device thread (playback_pull) each push fixed
// records into their own single-producer single-consumer ring, which
// #trace_drain empties from a Ruby thread.  Clock reads and stores only (no
// Ruby, no allocation, no locks on either thread); a full ring drops the
// record and counts it.  Times are CLOCK_MONOTONIC nanoseconds (Ruby's
// Process.clock_gettime(Process::CLOCK_MONOTONIC, :nanosecond)); CPU times
// are the writing thread's CLOCK_THREAD_CPUTIME_ID.

// One #write: when it started and returned, its waits for room, the
// writing thread's CPU time at both ends, and the queue.
struct pb_trace_write {
	int64_t enter_ns; // #write called
	int64_t exit_ns; // #write returning
	int64_t wait_ns; // time spent waiting for room (without the GVL, plus getting it back)
	int64_t room_ns; // the last wait found room (0: no wait)
	int64_t back_ns; // the GVL back after that wait (0: no wait)
	int64_t pull_ns; // the device pull before room_ns (the one that made room)
	int64_t cpu_enter_ns; // the writing thread's CPU time at enter_ns
	int64_t cpu_exit_ns;
	int64_t queued; // device frames queued at enter_ns
	int64_t queue_limit;
	int64_t frames; // device frames written
};
#define PB_TRACE_WRITE_FIELDS 11

// One counted underrun (stats[:underruns] + 1): the pull that ran short and
// the dry pulls after it, until a pull with enough audio or the next
// counted underrun.
struct pb_trace_gap {
	int64_t start_ns; // the pull that ran short
	int64_t end_ns; // the gap's last short pull
	int64_t since_ns; // from the pull before it to start_ns (device thread lateness)
	int64_t frames; // frames that pull asked for
	int64_t available; // frames queued then
	int64_t short_frames; // frames the ring didn't have, over the gap's pulls
	int64_t pulls; // short pulls in the gap
	int64_t queue_limit; // the writer's queue limit then
	int64_t write_pos; // frames written by then
	int64_t underrun; // stats[:underruns] after this one
	int64_t late_ns; // the longest time between two pulls in the PB_TRACE_RECENT_NS before
	int64_t late_at_ns; // when that pull came
};
#define PB_TRACE_GAP_FIELDS 12

// How far back a gap looks for a late pull (the device thread stalled, then
// caught up at once, draining the queue in a burst).
#define PB_TRACE_RECENT_NS 250000000LL

struct pb_trace {
	_Atomic int on;

	struct pb_trace_write *writes;
	size_t write_cap; // a power of two
	_Atomic size_t write_head; // writer
	_Atomic size_t write_tail; // reader
	_Atomic size_t write_lost;
	struct pb_trace_write wcur; // writer only: the write in progress

	struct pb_trace_gap *gaps;
	size_t gap_cap;
	_Atomic size_t gap_head; // device thread
	_Atomic size_t gap_tail; // reader
	_Atomic size_t gap_lost;
	struct pb_trace_gap gcur; // device thread only: the gap in progress
	int gap_open;

	// Device thread pulls: the latest one's time (also read by the writer),
	// how many, the longest time between two, and how many came more than
	// twice the period after the one before
	_Atomic int64_t last_pull_ns;
	_Atomic size_t pulls;
	_Atomic int64_t max_since_ns;
	_Atomic size_t late_pulls;
	int64_t period_ns;
	int64_t recent_since_ns; // device thread only: the longest time between pulls lately
	int64_t recent_at_ns; // and when
};

static inline int64_t pb_trace_now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static inline int64_t pb_trace_cpu(void)
{
	struct timespec ts;
	if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) != 0) {
		return -1;
	}
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

// The trace while it's on, else NULL (one acquire load when off).
static inline struct pb_trace *pb_trace_on(struct playback *p)
{
	struct pb_trace *t = atomic_load_explicit(&p->trace, memory_order_acquire);
	return t != NULL && atomic_load_explicit(&t->on, memory_order_relaxed) ? t : NULL;
}

// Device thread: a gap ended (or the next counted underrun began).
static void pb_trace_push_gap(struct pb_trace *t)
{
	size_t head = atomic_load_explicit(&t->gap_head, memory_order_relaxed);
	size_t tail = atomic_load_explicit(&t->gap_tail, memory_order_acquire);
	if (head - tail >= t->gap_cap) {
		atomic_fetch_add_explicit(&t->gap_lost, 1, memory_order_relaxed);
	} else {
		t->gaps[head & (t->gap_cap - 1)] = t->gcur;
		atomic_store_explicit(&t->gap_head, head + 1, memory_order_release);
	}
	t->gap_open = 0;
}

// Device thread, every pull while tracing: +available+ of +frames+ were
// queued; +counted+ if this pull counted an underrun; +wp+ the write
// position it read.
static void pb_trace_pull(struct pb_trace *t, struct playback *p, size_t frames, size_t available, int counted, size_t wp)
{
	int64_t now = pb_trace_now();
	int64_t last = atomic_load_explicit(&t->last_pull_ns, memory_order_relaxed);
	int64_t since = last ? now - last : 0;
	atomic_store_explicit(&t->last_pull_ns, now, memory_order_release);
	atomic_fetch_add_explicit(&t->pulls, 1, memory_order_relaxed);
	if (since > atomic_load_explicit(&t->max_since_ns, memory_order_relaxed)) {
		atomic_store_explicit(&t->max_since_ns, since, memory_order_relaxed);
	}
	if (t->period_ns > 0 && since > 2 * t->period_ns) {
		atomic_fetch_add_explicit(&t->late_pulls, 1, memory_order_relaxed);
	}
	if (since >= t->recent_since_ns || now - t->recent_at_ns > PB_TRACE_RECENT_NS) {
		t->recent_since_ns = since;
		t->recent_at_ns = now;
	}

	if (available < frames) {
		if (counted) {
			if (t->gap_open) {
				pb_trace_push_gap(t);
			}
			t->gcur = (struct pb_trace_gap){
				.start_ns = now,
				.end_ns = now,
				.since_ns = since,
				.frames = (int64_t)frames,
				.available = (int64_t)available,
				.short_frames = (int64_t)(frames - available),
				.pulls = 1,
				.queue_limit = (int64_t)p->queue_limit,
				.write_pos = (int64_t)wp,
				.underrun = (int64_t)atomic_load_explicit(&p->underruns, memory_order_relaxed),
				.late_ns = t->recent_since_ns,
				.late_at_ns = t->recent_at_ns,
			};
			t->gap_open = 1;
		} else if (t->gap_open) {
			t->gcur.end_ns = now;
			t->gcur.short_frames += (int64_t)(frames - available);
			t->gcur.pulls++;
		}
	} else if (t->gap_open) {
		pb_trace_push_gap(t);
	}
}

// Writer: #write started.
static inline void pb_trace_write_start(struct playback *p, struct pb_trace *t)
{
	t->wcur = (struct pb_trace_write){
		.enter_ns = pb_trace_now(),
		.cpu_enter_ns = pb_trace_cpu(),
		.queued = (int64_t)(atomic_load_explicit(&p->write_pos, memory_order_relaxed) -
			atomic_load_explicit(&p->read_pos, memory_order_acquire)),
		.queue_limit = (int64_t)p->queue_limit,
	};
}

// Writer: #write returning after writing +frames+ device frames.
static void pb_trace_write_end(struct pb_trace *t, size_t frames)
{
	t->wcur.frames = (int64_t)frames;
	t->wcur.exit_ns = pb_trace_now();
	t->wcur.cpu_exit_ns = pb_trace_cpu();

	size_t head = atomic_load_explicit(&t->write_head, memory_order_relaxed);
	size_t tail = atomic_load_explicit(&t->write_tail, memory_order_acquire);
	if (head - tail >= t->write_cap) {
		atomic_fetch_add_explicit(&t->write_lost, 1, memory_order_relaxed);
		return;
	}
	t->writes[head & (t->write_cap - 1)] = t->wcur;
	atomic_store_explicit(&t->write_head, head + 1, memory_order_release);
}

static size_t pb_trace_pow2(size_t n)
{
	size_t c = 16;
	while (c < n) {
		c <<= 1;
	}
	return c;
}

static void pb_trace_free(struct pb_trace *t)
{
	if (t != NULL) {
		free(t->writes);
		free(t->gaps);
		free(t);
	}
}

// Releases the device and context (not the ring, which a writer in another
// thread may still be looking at until it sees that the output is closed).
static void playback_release_device(struct playback *p)
{
	p->info.ready = 0;

	// A forked child has no device thread to stop; leave the copies alone.
	if (p->pid != getpid()) {
		p->device_ready = 0;
		p->context_ready = 0;
		return;
	}

	if (p->jack) {
		mb_jack_detach(&p->unit);
	}

	if (p->device_ready) {
		ma_device_uninit(&p->device);
		p->device_ready = 0;
	}

	if (p->context_ready) {
		ma_context_uninit(&p->context);
		p->context_ready = 0;
	}
}

static void playback_wake_writer(struct playback *p)
{
	pthread_mutex_lock(&p->lock);
	p->interrupted = 1;
	pthread_cond_broadcast(&p->space);
	pthread_mutex_unlock(&p->lock);
}

static void playback_free(void *ptr)
{
	struct playback *p = ptr;

	atomic_store(&p->open, 0);
	playback_release_device(p);

	free(p->data);
	free(p->capture);
	free(p->in_buf);
	free(p->out_buf);
	pb_trace_free(atomic_load(&p->trace));
	mb_conceal_free(&p->conceal);
	if (p->src != NULL) {
		src_delete(p->src);
	}

	if (p->pid == getpid()) {
		pthread_cond_destroy(&p->space);
		pthread_mutex_destroy(&p->lock);
	}

	free(p);
}

static size_t playback_memsize(const void *ptr)
{
	const struct playback *p = ptr;
	return sizeof(*p) + (p->capacity + p->capture_frames + p->in_cap + p->out_cap) * p->out_channels * sizeof(float);
}

static const rb_data_type_t playback_type = {
	.wrap_struct_name = "MB::Sound::FastAudio::Playback",
	.function = {
		.dmark = NULL,
		.dfree = playback_free,
		.dsize = playback_memsize,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static struct playback *get_playback(VALUE self)
{
	struct playback *p;
	TypedData_Get_Struct(self, struct playback, &playback_type, p);
	if (p->data == NULL) {
		rb_raise(cError, "Playback was not initialized");
	}
	return p;
}

// Copies +count+ interleaved frames from ring position +pos+ into +out+,
// then silence up to +frames+.
static void playback_copy(struct playback *p, float *out, size_t pos, size_t count, size_t frames)
{
	size_t ch = p->out_channels;

	// Copy in up to two pieces, around the end of the ring
	size_t start = pos & (p->capacity - 1);
	size_t first = p->capacity - start;
	if (first > count) {
		first = count;
	}
	memcpy(out, p->data + start * ch, first * ch * sizeof(float));
	memcpy(out + first * ch, p->data, (count - first) * ch * sizeof(float));

	if (count < frames) {
		memset(out + count * ch, 0, (frames - count) * ch * sizeof(float));
	}
}

// The start (start-underrun-1): true once a new playback may take queued
// audio, with +available+ frames queued (+quiet+: the writer marked their
// end).  Until then the device plays silence and takes nothing, as before
// the first write.  It starts when the queue first holds queue_limit
// frames (the writer fills it to that, and keeps it there from then on),
// when the writer marks the end of its audio (#end_stream after a sound
// shorter than the queue), or once the device has waited queue_limit
// frames since audio arrived (a slow first render starts no later than a
// sound written behind a full queue plays).  Taking the first buffer at
// once ran dry whenever a device period was longer than the writes and
// came before the second one (128-frame writes on JACK's 256-frame
// periods: an underrun in 2-7% of starts with nothing stalled), and left
// the first buffers' render costs no margin.  Device thread only.
static int playback_primed(struct playback *p, size_t available, int quiet)
{
	return available > 0 && (available >= p->queue_limit || quiet || p->primed_wait >= p->queue_limit);
}

// Takes +frames+ interleaved frames from the ring into +out+ (silence where
// it runs out), for miniaudio's device thread or JACK's.  Realtime safe: no
// Ruby, no allocation, no blocking locks.  Returns the ring frames taken;
// with +lead+, sets it to where in +out+ they start (after the end of a
// concealment landing, else 0).
static size_t playback_pull(struct playback *p, float *out, size_t frames, size_t *lead)
{
	size_t ch = p->out_channels;

	size_t rp = atomic_load_explicit(&p->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&p->write_pos, memory_order_acquire);
	size_t available = wp - rp;
	int quiet = atomic_load_explicit(&p->quiet_pos, memory_order_relaxed) == wp;
	if (p->priming) {
		if (playback_primed(p, available, quiet)) {
			p->priming = 0;
		} else {
			// Queued audio waits for the start (see playback_primed)
			if (available > 0) {
				p->primed_wait += frames;
			}
			available = 0;
			wp = rp;
		}
	}
	// (while concealing, frames wait in the ring until the grains have
	// landed on them; see mb_conceal_take)
	size_t count = mb_conceal_take(&p->conceal, available, frames);
	if (lead != NULL) {
		// (mb_conceal_process plays the rest of a landing first)
		int landing = p->conceal.mode == MB_CONCEAL_REPEAT && p->conceal.active && p->conceal.landing;
		*lead = landing ? (p->conceal.land_left < frames ? p->conceal.land_left : frames) : 0;
	}

	playback_copy(p, out, rp, count, frames);

	if (p->conceal.mode == MB_CONCEAL_REPEAT) {
		int was_active = p->conceal.active;
		size_t concealed = mb_conceal_process(&p->conceal, out, frames, count, quiet);
		if (was_active || concealed) {
			p->conceal_touched = 1;
			atomic_store_explicit(&p->concealed_frames, p->conceal.frames, memory_order_relaxed);
			atomic_store_explicit(&p->concealed_gaps, p->conceal.events, memory_order_relaxed);
		}
	}

	int counted = 0;
	if (available < frames) {
		// Count each time the audio runs out, not every silent callback
		// (audio shorter than one callback ran out too)
		if (available > 0 || !p->starving) {
			atomic_fetch_add_explicit(&p->underruns, 1, memory_order_relaxed);
			p->starving = 1;
			counted = 1;
		}
	} else {
		p->starving = 0;
	}

	struct pb_trace *trace = pb_trace_on(p);
	if (trace != NULL) {
		pb_trace_pull(trace, p, frames, available, counted, wp);
	}

	atomic_store_explicit(&p->read_pos, rp + count, memory_order_release);
	atomic_fetch_add_explicit(&p->frames_played, frames, memory_order_relaxed);
	if (frames > atomic_load_explicit(&p->max_callback, memory_order_relaxed)) {
		atomic_store_explicit(&p->max_callback, frames, memory_order_relaxed);
	}

	if (p->capture != NULL) {
		size_t length = atomic_load_explicit(&p->capture_length, memory_order_relaxed);
		if (length < p->capture_frames) {
			size_t n = p->capture_frames - length;
			if (n > frames) {
				n = frames;
			}
			memcpy(p->capture + length * ch, out, n * ch * sizeof(float));
			atomic_store_explicit(&p->capture_length, length + n, memory_order_release);
		}
	}

	// Wake the writer if it's waiting, without ever blocking this thread
	if (pthread_mutex_trylock(&p->lock) == 0) {
		pthread_cond_signal(&p->space);
		pthread_mutex_unlock(&p->lock);
	}

	return count;
}

// miniaudio's device thread
// Device thread (miniaudio's or JACK's; CoreAudio's I/O thread on macOS):
// reads the thread's scheduling on the first call and every
// AUDIO_SCHED_EVERY calls after (two system calls on Linux, a few Mach
// calls on macOS, none of them blocking), since the sound server may
// raise the thread after it starts.
static void note_audio_sched(struct playback *p)
{
	if (p->sched_calls++ % AUDIO_SCHED_EVERY == 0) {
		atomic_store_explicit(&p->audio_sched, mb_sched_read_self(), memory_order_relaxed);
	}
}

static void playback_callback(ma_device *device, void *output, const void *input, ma_uint32 frames)
{
	(void)input;
	struct playback *p = device->pUserData;
	note_audio_sched(p);
	if (atomic_load_explicit(&p->hold_device, memory_order_relaxed)) {
		// (specs: a device that runs without taking anything, like one
		// whose driver stalled; see #hold_device)
		memset(output, 0, (size_t)frames * p->out_channels * sizeof(float));
		return;
	}
	playback_pull(p, output, frames, NULL);
}

// JACK's thread: the ring's interleaved frames to one buffer per port
//
// An asynchronous JACK server (jackd without --sync) can call a late client
// twice in one server cycle (see midi_in_process): both calls get the
// cycle's frame time and its port buffers, and only what the last one
// leaves in them is played.  Pulling a new period in the second call would
// lose the first one, so a cycle with the last cycle's frame time writes
// that cycle's period again (still in the ring: the ring holds a period
// more than the queue, so the writer can't have reached it), leaving the
// ring, the device clock, and #jack_clock as they were.  Frame times
// always move between real cycles, so nothing else changes.
//
// After its pull, each real cycle publishes where the next one starts (see
// #jack_clock).  While the ring keeps up that is the same map as where
// this cycle started, but a cycle that ran short (before the first write,
// or an underrun) pads its end with silence, so the next queued frame
// leaves at the next cycle's start, not right after the last one played.
// Publishing the cycle's start put the first queued frame a period early
// when the ring had been empty, and with it the first notes a Session's
// MIDI out queued before its first audio left (midi-out-first-note).
static void playback_jack_process(struct mb_jack_unit *unit, uint32_t nframes)
{
	struct playback *p = unit->user;
	size_t ch = p->out_channels;
	float *buffers[MB_JACK_MAX_PORTS];

	note_audio_sched(p);

	for (size_t c = 0; c < ch; c++) {
		buffers[c] = mb_jack_port_buffer(unit->ports[c], nframes);
	}

	uint32_t frame = mb_jack_last_frame_time();
	int repeat = p->jack_cycled && frame == p->cycle_frame;
	size_t start = 0, count = 0;
	if (repeat) {
		atomic_fetch_add_explicit(&p->jack_repeated, 1, memory_order_relaxed);
		if (p->conceal_touched) {
			// The first call concealed a gap or crossfaded out of one,
			// which the ring doesn't hold; jackd2 keeps the output
			// port's buffer as that call left it.
			return;
		}
		start = p->cycle_read_pos;
		count = atomic_load_explicit(&p->read_pos, memory_order_relaxed) - start;
		if (count > nframes || count + p->max_queue > p->capacity) {
			// The period grew since opening, so the writer may have
			// reused those frames; leave the buffers as the first call
			// left them (jackd2 keeps an output port's buffer).
			return;
		}
	} else {
		p->cycle_frame = frame;
		p->cycle_read_pos = atomic_load_explicit(&p->read_pos, memory_order_relaxed);
		p->jack_cycled = 1;
		p->conceal_touched = 0;
		p->cycle_runs = 0;
	}

	for (size_t done = 0; done < nframes; done += JACK_CHUNK) {
		size_t n = nframes - done < JACK_CHUNK ? nframes - done : JACK_CHUNK;
		if (repeat) {
			size_t have = count > done ? count - done : 0;
			playback_copy(p, jack_scratch, start + done, have < n ? have : n, n);
		} else {
			size_t pos = atomic_load_explicit(&p->read_pos, memory_order_relaxed);
			size_t lead;
			size_t took = playback_pull(p, jack_scratch, n, &lead);
			if (took > 0 && p->cycle_runs < PB_RUNS) {
				p->run_offset[p->cycle_runs] = (uint32_t)(done + lead);
				p->run_pos[p->cycle_runs] = pos;
				p->run_count[p->cycle_runs] = took;
				p->cycle_runs++;
			}
		}
		for (size_t i = 0; i < n; i++) {
			for (size_t c = 0; c < ch; c++) {
				buffers[c][done + i] = jack_scratch[i * ch + c];
			}
		}
	}

	if (!repeat) {
		p->cycle_holding = p->conceal.mode == MB_CONCEAL_REPEAT && p->conceal.active;
		if (p->priming) {
			// Queued frames still wait for the start unless the next
			// cycle's pull is sure to start (see playback_primed: the
			// queue and the wait only grow until then)
			size_t queued = atomic_load_explicit(&p->write_pos, memory_order_acquire) -
				atomic_load_explicit(&p->read_pos, memory_order_relaxed);
			if (queued == 0 || (queued < p->queue_limit && p->primed_wait < p->queue_limit)) {
				p->cycle_holding = 1;
			}
		}

		// Publish where the next cycle starts (see #jack_clock); the
		// reader retries while the sequence is odd or changed
		unsigned seq = atomic_load_explicit(&p->jack_seq, memory_order_relaxed);
		atomic_store_explicit(&p->jack_seq, seq + 1, memory_order_relaxed);
		atomic_thread_fence(memory_order_release);
		atomic_store_explicit(&p->jack_frame, frame + nframes, memory_order_relaxed);
		atomic_store_explicit(&p->jack_read_pos, atomic_load_explicit(&p->read_pos, memory_order_relaxed), memory_order_relaxed);
		atomic_store_explicit(&p->jack_played, atomic_load_explicit(&p->frames_played, memory_order_relaxed), memory_order_relaxed);
		atomic_store_explicit(&p->jack_seq, seq + 2, memory_order_release);
	}
}

// Marks the output stopped and wakes the writer (from a device thread)
static void playback_stop(struct playback *p)
{
	atomic_store(&p->stopped, 1);

	if (pthread_mutex_trylock(&p->lock) == 0) {
		pthread_cond_broadcast(&p->space);
		pthread_mutex_unlock(&p->lock);
	}
}

static void playback_jack_shutdown(struct mb_jack_unit *unit)
{
	playback_stop(unit->user);
}

static void playback_notification(const ma_device_notification *notification)
{
	if (notification->type == ma_device_notification_type_stopped) {
		playback_stop(notification->pDevice->pUserData);
	}
}

static VALUE playback_alloc(VALUE klass)
{
	struct playback *p = calloc(1, sizeof(struct playback));
	if (p == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate audio playback");
	}

	p->pid = getpid();
	atomic_store(&p->stall_ns, PB_STALL_NS);
	atomic_store(&p->quiet_pos, SIZE_MAX);
	pthread_mutex_init(&p->lock, NULL);
	pthread_cond_init(&p->space, NULL);

	return TypedData_Wrap_Struct(klass, &playback_type, p);
}

static double conceal_number(VALUE hash, const char *key)
{
	VALUE v = rb_hash_lookup2(hash, ID2SYM(rb_intern(key)), Qundef);
	if (v == Qundef) {
		rb_raise(rb_eArgError, "Concealment settings need :%s", key);
	}
	return NIL_P(v) ? 0 : NUM2DBL(v);
}

// Reads concealment settings from a Hash with every key of
// MB::Sound::Concealment::DEFAULTS (seconds; see mb_conceal.h), or nil for
// silence (no concealment).
static void conceal_settings_from(VALUE hash, struct mb_conceal_settings *s)
{
	memset(s, 0, sizeof(*s));
	if (NIL_P(hash)) {
		s->mode = MB_CONCEAL_SILENCE;
		return;
	}
	Check_Type(hash, T_HASH);

	VALUE mode = rb_hash_lookup2(hash, ID2SYM(rb_intern("mode")), Qnil);
	if (mode == ID2SYM(rb_intern("repeat"))) {
		s->mode = MB_CONCEAL_REPEAT;
	} else if (mode == ID2SYM(rb_intern("silence"))) {
		s->mode = MB_CONCEAL_SILENCE;
	} else {
		rb_raise(rb_eArgError, "Concealment mode must be :repeat or :silence (got %+"PRIsVALUE")", mode);
	}

	s->fixed = RTEST(rb_hash_lookup2(hash, ID2SYM(rb_intern("fixed")), Qfalse));
	s->history = conceal_number(hash, "history");
	s->grain_min = conceal_number(hash, "grain_min");
	s->grain_max = conceal_number(hash, "grain_max");
	s->hold = conceal_number(hash, "hold");
	s->fade = conceal_number(hash, "fade");
	s->quiet_fade = conceal_number(hash, "quiet_fade");
	s->return_fade = conceal_number(hash, "return_fade");
	s->match = conceal_number(hash, "match");
	s->search = conceal_number(hash, "search");
	s->align = conceal_number(hash, "align");
	VALUE level = rb_hash_lookup2(hash, ID2SYM(rb_intern("level")), Qundef);
	if (level == Qundef) {
		rb_raise(rb_eArgError, "Concealment settings need :level");
	}
	s->level_cap = !NIL_P(level);
	s->level = s->level_cap ? NUM2DBL(level) : 0;
	s->seed = NUM2ULL(rb_hash_lookup2(hash, ID2SYM(rb_intern("seed")), INT2FIX(0)));

	if (s->mode == MB_CONCEAL_REPEAT) {
		if (!(s->grain_min > 0 && s->grain_max >= s->grain_min && s->match > 0 && s->search >= 0 && s->return_fade > 0 && s->hold >= 0 &&
				s->align >= 0 && s->align <= 0.05 && isfinite(s->level) &&
				s->history >= s->grain_max + s->match && s->history <= 2.0 && s->return_fade <= s->history)) {
			rb_raise(rb_eArgError, "Bad concealment settings (see MB::Sound::Concealment.settings)");
		}
	}
}

// Opens the device (with the context already initialized), raising on
// failure.  See playback_initialize.
// Opens the device at +sample_rate+, or at the device's own rate if it
// can't run at that one.  With +allow_rate_change+, CoreAudio may change
// the device's system-wide rate (miniaudio's allowNominalSampleRateChange).
static void playback_open_device(struct playback *p, long device_index, ma_uint32 sample_rate, ma_uint32 period, int allow_rate_change)
{
	ma_device_id *device_id = NULL;

	if (device_index >= 0) {
		ma_device_info *infos;
		ma_uint32 count;
		ma_result result = ma_context_get_devices(&p->context, &infos, &count, NULL, NULL);
		if (result != MA_SUCCESS) {
			rb_raise(cError, "Could not list audio devices: %s", ma_result_description(result));
		}
		if ((ma_uint32)device_index >= count) {
			rb_raise(cError, "Audio device %ld does not exist (%u playback devices)", device_index, count);
		}
		device_id = &infos[device_index].id;
	}

	ma_device_config config = ma_device_config_init(ma_device_type_playback);
	config.playback.pDeviceID = device_id;
	config.playback.format = ma_format_f32;
	config.playback.channels = p->out_channels;
	config.sampleRate = sample_rate;
	config.periodSizeInFrames = period;
	config.performanceProfile = ma_performance_profile_low_latency;
	config.dataCallback = playback_callback;
	config.notificationCallback = playback_notification;
	config.pUserData = p;
	config.coreaudio.allowNominalSampleRateChange = allow_rate_change ? MA_TRUE : MA_FALSE;

	ma_result result = ma_device_init(&p->context, &config, &p->device);
	if (result != MA_SUCCESS) {
		rb_raise(cError, "Could not open audio device: %s", ma_result_description(result));
	}
	p->device_ready = 1;

	// Run the device at its own rate instead of letting miniaudio resample
	// (its resampler is linear); the writer resamples with libsamplerate.
	ma_uint32 device_rate = p->device.playback.internalSampleRate;
	if (sample_rate != 0 && device_rate != 0 && device_rate != sample_rate) {
		ma_device_uninit(&p->device);
		p->device_ready = 0;

		config.sampleRate = device_rate;
		result = ma_device_init(&p->context, &config, &p->device);
		if (result != MA_SUCCESS) {
			rb_raise(cError, "Could not open audio device at %u Hz: %s", device_rate, ma_result_description(result));
		}
		p->device_ready = 1;
	}
}

struct open_args {
	struct playback *p;
	VALUE backends;
	long device_index;
	const char *client_name;
	ma_uint32 sample_rate;
	ma_uint32 device_rate;
	ma_uint32 period;
	int resample_quality;
	int allow_rate_change;
	VALUE jack_ports; // port names on the shared JACK client, or nil
};

// Sets up resampling and allocates the ring once the device's rate and
// period are known (p->info).
static void playback_setup_queue(struct playback *p, struct open_args *a)
{
	// Resample from the writer's rate to the device's, unless told not to
	// (then the writer must use the device's rate; see #sample_rate).
	ma_uint32 device_rate = p->info.rate;
	p->input_rate = device_rate;
	if (a->sample_rate != 0 && device_rate != a->sample_rate && a->resample_quality >= 0) {
		int error = 0;
		p->src = src_new(a->resample_quality, p->out_channels, &error);
		if (p->src == NULL) {
			rb_raise(cError, "Could not start resampling from %u to %u Hz: %s", a->sample_rate, device_rate, src_strerror(error));
		}
		p->src_ratio = (double)device_rate / a->sample_rate;
		p->input_rate = a->sample_rate;

		// The queue limits were given at the writer's rate
		p->queue_limit = (size_t)ceil(p->queue_limit * p->src_ratio);
		p->max_queue = (size_t)ceil(p->max_queue * p->src_ratio);
	}

	// The queue must hold at least two device periods, or the device runs
	// dry on every callback.  The ring is allocated now that the period is
	// known (the callback only runs after the device starts).
	size_t min_queue = 2 * (size_t)p->info.period;
	if (p->queue_limit < min_queue) {
		p->queue_limit = min_queue;
	}
	if (p->max_queue < p->queue_limit) {
		p->max_queue = p->queue_limit;
	}

	// JACK's ring holds a period more, so the last period is still there
	// when a repeated cycle writes it again (see playback_jack_process).
	size_t need = p->max_queue + (p->jack ? (size_t)p->info.period : 0);
	size_t capacity = 16;
	while (capacity < need) {
		capacity <<= 1;
	}

	p->data = calloc(capacity * p->out_channels, sizeof(float));
	if (p->data == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate the audio queue");
	}
	p->capacity = capacity;

	// Concealment history at the device's rate
	if (mb_conceal_init(&p->conceal, &p->conceal_settings, p->out_channels, device_rate) != 0) {
		rb_raise(rb_eNoMemError, "Could not allocate the underrun concealment history");
	}
}

static VALUE playback_open_body(VALUE arg)
{
	struct open_args *a = (struct open_args *)arg;
	struct playback *p = a->p;

	if (!NIL_P(a->jack_ports)) {
		p->jack = 1;
		p->unit.process = playback_jack_process;
		p->unit.shutdown = playback_jack_shutdown;
		p->unit.user = p;
		p->unit.early = 1; // (before timed MIDI outputs: see midi_ring_frame)
		p->serial = atomic_fetch_add(&playback_serials, 1) + 1;
		jack_register_ports(&p->unit, a->client_name, a->jack_ports, 0, 1);
		dev_info_from_jack(&p->info);
		playback_setup_queue(p, a);

		atomic_store(&p->open, 1);
		mb_jack_attach(&p->unit);
		return Qnil;
	}

	init_context(&p->context, a->backends, a->client_name);
	p->context_ready = 1;

	ma_uint32 ask = a->device_rate ? a->device_rate : a->sample_rate;
	playback_open_device(p, a->device_index, ask, a->period, a->allow_rate_change);
	dev_info_from_miniaudio(&p->info, &p->device, 0);
	playback_setup_queue(p, a);

	atomic_store(&p->open, 1);
	ma_result result = ma_device_start(&a->p->device);
	if (result != MA_SUCCESS) {
		atomic_store(&p->open, 0);
		rb_raise(cError, "Could not start audio device: %s", ma_result_description(result));
	}

	return Qnil;
}

static VALUE playback_open_rescue(VALUE arg, VALUE exception)
{
	playback_release_device(((struct open_args *)arg)->p);
	rb_exc_raise(exception);
	return Qnil;
}

/*
 * call-seq:
 *   Playback.new(backends, device_index, client_name, in_channels, out_channels,
 *                sample_rate, device_rate, period, queue_frames, capture_frames,
 *                resample_quality, allow_rate_change, max_queue_frames)
 *
 * Opens and starts a playback device.  +backends+ is an Array of backend
 * Symbols in order of preference, or nil.  +device_index+ is an index into
 * FastAudio.devices' playback list for the same backends, or -1 for the
 * default device.  +client_name+ names the JACK client.  +in_channels+ must
 * be 1 (fanned out to every device channel) or +out_channels+.
 *
 * +sample_rate+ is the rate #write's audio is at (0 for the device's rate).
 * +device_rate+ is the rate to open the device at (0 for +sample_rate+); a
 * device that can't run at it is reopened at its own rate (see
 * #device_rate).  When the device's rate differs from +sample_rate+, #write
 * resamples with libsamplerate converter +resample_quality+ (0 best sinc, 1
 * medium sinc, 2 fastest sinc, 3 zero-order hold, 4 linear), or with -1 it
 * doesn't, and #sample_rate is the device's rate.  +allow_rate_change+ lets
 * CoreAudio change the device's system-wide rate to the one asked for.
 *
 * +period+ is the device period in frames (0 for miniaudio's low-latency
 * default).  +queue_frames+ (at +sample_rate+) is the most audio #write
 * queues ahead of the device, which sets the output latency, and
 * +max_queue_frames+ (also at +sample_rate+; 0 for +queue_frames+) the most
 * #queue_limit= may raise it to later (the ring is sized for it).
 * +capture_frames+ records that many played frames for #captured (0 for
 * none; for specs).
 *
 * With +jack_ports+ (an Array of port names, one per output channel), the
 * output is a set of ports on the process's shared JACK client named
 * +client_name+ (opened on first use) instead of a miniaudio device, so
 * every JACK port of the process is on one JACK/PipeWire node; +backends+,
 * +device_index+, +device_rate+, +period+, and +allow_rate_change+ are
 * ignored, and the JACK server's rate and buffer size are the device's.
 *
 * +conceal+ is a Hash of underrun concealment settings (every key of
 * MB::Sound::Concealment::DEFAULTS, in seconds; see mb_conceal.h), or nil
 * for silence when the queue runs dry (the old behavior).
 */
static VALUE playback_initialize(int argc, VALUE *argv, VALUE self)
{
	VALUE backends, device_index, client_name, in_channels, out_channels, sample_rate, device_rate,
	      period, queue_frames, capture_frames, resample_quality, allow_rate_change, max_queue_frames,
	      jack_ports, conceal;
	rb_check_arity(argc, 13, 15);
	backends = argv[0];
	device_index = argv[1];
	client_name = argv[2];
	in_channels = argv[3];
	out_channels = argv[4];
	sample_rate = argv[5];
	device_rate = argv[6];
	period = argv[7];
	queue_frames = argv[8];
	capture_frames = argv[9];
	resample_quality = argv[10];
	allow_rate_change = argv[11];
	max_queue_frames = argv[12];
	jack_ports = argc > 13 ? argv[13] : Qnil;
	conceal = argc > 14 ? argv[14] : Qnil;

	struct playback *p;
	TypedData_Get_Struct(self, struct playback, &playback_type, p);
	if (p->data != NULL) {
		rb_raise(cError, "Playback is already initialized");
	}

	int in_ch = NUM2INT(in_channels);
	int out_ch = NUM2INT(out_channels);
	if (out_ch < 1 || out_ch > MAX_CHANNELS) {
		rb_raise(rb_eArgError, "Output channels must be 1..%d (got %d)", MAX_CHANNELS, out_ch);
	}
	if (in_ch != 1 && in_ch != out_ch) {
		rb_raise(rb_eArgError, "Input channels must be 1 or %d (got %d)", out_ch, in_ch);
	}
	if (!NIL_P(jack_ports)) {
		Check_Type(jack_ports, T_ARRAY);
		if (RARRAY_LEN(jack_ports) != out_ch) {
			rb_raise(rb_eArgError, "Pass one JACK port name per output channel (%d, got %ld)", out_ch, RARRAY_LEN(jack_ports));
		}
	}

	long queue = NUM2LONG(queue_frames);
	if (queue < 16 || queue > (1L << 24)) {
		rb_raise(rb_eArgError, "Queue size must be 16..%ld frames (got %ld)", 1L << 24, queue);
	}

	long max_queue = NUM2LONG(max_queue_frames);
	if (max_queue < 0 || max_queue > (1L << 24)) {
		rb_raise(rb_eArgError, "Maximum queue size must be 0..%ld frames (got %ld)", 1L << 24, max_queue);
	}

	long capture = NUM2LONG(capture_frames);
	if (capture < 0 || capture > (1L << 26)) {
		rb_raise(rb_eArgError, "Capture length must be 0..%ld frames (got %ld)", 1L << 26, capture);
	}

	int quality = NUM2INT(resample_quality);
	if (quality < -1 || quality > SRC_LINEAR) {
		rb_raise(rb_eArgError, "Resample quality must be -1..%d (got %d)", SRC_LINEAR, quality);
	}

	struct open_args args = {
		.p = p,
		.backends = backends,
		.device_index = NUM2LONG(device_index),
		.client_name = StringValueCStr(client_name),
		.sample_rate = NUM2UINT(sample_rate),
		.device_rate = NUM2UINT(device_rate),
		.period = NUM2UINT(period),
		.resample_quality = quality,
		.allow_rate_change = RTEST(allow_rate_change),
		.jack_ports = jack_ports,
	};

	p->in_channels = in_ch;
	p->out_channels = out_ch;
	p->queue_limit = queue;
	p->max_queue = max_queue;
	p->starving = 1; // silence before the first write isn't an underrun
	p->priming = 1; // (see playback_primed)
	conceal_settings_from(conceal, &p->conceal_settings);

	if (capture > 0) {
		p->capture = calloc(capture * out_ch, sizeof(float));
		if (p->capture == NULL) {
			rb_raise(rb_eNoMemError, "Could not allocate the capture buffer");
		}
		p->capture_frames = capture;
	}

	rb_rescue2(playback_open_body, (VALUE)&args, playback_open_rescue, (VALUE)&args, rb_eException, (VALUE)0);

	RB_GC_GUARD(client_name);
	RB_GC_GUARD(jack_ports);

	return self;
}

static void check_open(struct playback *p)
{
	if (p->pid != getpid()) {
		rb_raise(rb_eIOError, "This audio output was opened by another process (pid %d)", (int)p->pid);
	}
	if (!atomic_load(&p->open)) {
		rb_raise(rb_eIOError, "This output is closed");
	}
	if (atomic_load(&p->stopped)) {
		rb_raise(cError, atomic_load(&p->stalled) ? "The audio device stopped responding" : "The audio device stopped");
	}
}

static size_t queued_frames(struct playback *p)
{
	return atomic_load_explicit(&p->write_pos, memory_order_relaxed) -
		atomic_load_explicit(&p->read_pos, memory_order_acquire);
}

struct wait_args {
	struct playback *p;
	size_t want;
	struct pb_trace *trace; // the dropout trace, if on
	int64_t room_ns; // (trace only) when the wait found room
	int64_t pull_ns; // (trace only) the device pull before that
};

// Waits (without the GVL) until +want+ frames fit in the queue, the output
// closes or stops, or Ruby interrupts the thread.
static void *wait_for_space(void *arg)
{
	struct wait_args *a = arg;
	struct playback *p = a->p;

	// A miniaudio device that stops pulling without telling (reconnect-2:
	// a CoreAudio reroute whose restart failed, a PulseAudio server that
	// died) leaves this writer waiting for room that never comes.  So a
	// wait that sees no pull for stall_ns marks the device stopped and
	// stalled (MB::Sound::Reconnector then reopens it), but only after
	// waking at least half as often as its timeout allows in that time: a
	// machine frozen as a whole (a VM pause, sleep) wakes the writer once,
	// before the device thread has run again, and doesn't count.  JACK
	// devices have the server's shutdown callback instead.
	size_t last_read = atomic_load_explicit(&p->read_pos, memory_order_acquire);
	int64_t moved_ns = pb_trace_now();
	int64_t polls = 0;

	pthread_mutex_lock(&p->lock);
	while (!p->interrupted && atomic_load(&p->open) && !atomic_load(&p->stopped)) {
		size_t queued = queued_frames(p);
		if (queued <= p->queue_limit && p->queue_limit - queued >= a->want) {
			if (a->trace != NULL) {
				a->room_ns = pb_trace_now();
				a->pull_ns = atomic_load_explicit(&a->trace->last_pull_ns, memory_order_acquire);
			}
			break;
		}

		int64_t stall_ns = p->jack ? 0 : atomic_load_explicit(&p->stall_ns, memory_order_relaxed);
		if (stall_ns > 0) {
			size_t read = atomic_load_explicit(&p->read_pos, memory_order_acquire);
			int64_t now = pb_trace_now();
			if (read != last_read) {
				last_read = read;
				moved_ns = now;
				polls = 0;
			} else if (++polls * WAIT_TIMEOUT_NS * 2 >= stall_ns && now - moved_ns >= stall_ns) {
				atomic_store(&p->stalled, 1);
				atomic_store(&p->stopped, 1);
				break;
			}
		}

		struct timespec ts;
		clock_gettime(CLOCK_REALTIME, &ts);
		ts.tv_nsec += WAIT_TIMEOUT_NS;
		if (ts.tv_nsec >= 1000000000) {
			ts.tv_sec++;
			ts.tv_nsec -= 1000000000;
		}
		pthread_cond_timedwait(&p->space, &p->lock, &ts);
	}
	pthread_mutex_unlock(&p->lock);

	return NULL;
}

static void unblock_wait(void *arg)
{
	playback_wake_writer(arg);
}

// Grows *buf to hold at least +frames+ frames of +channels+ floats.
static void grow_buffer(float **buf, size_t *cap, size_t frames, size_t channels)
{
	if (*cap >= frames) {
		return;
	}

	float *bigger = realloc(*buf, frames * channels * sizeof(float));
	if (bigger == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate %zu audio frames", frames);
	}
	*buf = bigger;
	*cap = frames;
}

// Copies +count+ interleaved device-rate frames into the ring, waiting
// without the GVL while the queue is full (see #write).
static void push_frames(struct playback *p, const float *frames, size_t count, struct pb_trace *trace)
{
	size_t mask = p->capacity - 1;
	size_t out_ch = p->out_channels;
	size_t done = 0;

	while (done < count) {
		size_t queued = queued_frames(p);
		size_t room = queued < p->queue_limit ? p->queue_limit - queued : 0;

		if (room == 0) {
			// Wait until the rest of this write fits (the room left was
			// filled above), so writes top the queue up steadily and the
			// writer's calls are evenly spaced.  Only a write larger
			// than half the queue waits for half of it at a time.
			size_t want = count - done;
			if (want > p->queue_limit / 2) {
				want = p->queue_limit / 2;
			}

			struct wait_args args = { p, want, trace, 0, 0 };
			p->interrupted = 0;
			int64_t waited = trace != NULL ? pb_trace_now() : 0;
			rb_thread_call_without_gvl(wait_for_space, &args, unblock_wait, p);
			if (trace != NULL) {
				int64_t back = pb_trace_now();
				trace->wcur.wait_ns += back - waited;
				if (args.room_ns) {
					trace->wcur.room_ns = args.room_ns;
					trace->wcur.pull_ns = args.pull_ns;
					trace->wcur.back_ns = back;
				}
			}
			rb_thread_check_ints();
			check_open(p);
			continue;
		}

		size_t n = count - done;
		if (n > room) {
			n = room;
		}

		// Copy in up to two pieces, around the end of the ring
		size_t wp = atomic_load_explicit(&p->write_pos, memory_order_relaxed);
		size_t start = wp & mask;
		size_t first = p->capacity - start;
		if (first > n) {
			first = n;
		}
		memcpy(p->data + start * out_ch, frames + done * out_ch, first * out_ch * sizeof(float));
		memcpy(p->data, frames + (done + first) * out_ch, (n - first) * out_ch * sizeof(float));
		atomic_store_explicit(&p->write_pos, wp + n, memory_order_release);

		done += n;
	}
}

// Casts +value+ to a contiguous 1D SFloat (copying only if needed).
static VALUE to_contiguous_sfloat(VALUE value)
{
	value = rb_funcall(numo_cSFloat, rb_intern("cast"), 1, value);

	if (RNARRAY_NDIM(value) != 1) {
		rb_raise(rb_eArgError, "Each channel must be a 1D NArray (got %d dimensions)", RNARRAY_NDIM(value));
	}

	if (!RTEST(nary_check_contiguous(value))) {
		value = nary_dup(value);
	}

	return value;
}

// #write's work (see playback_write), with the dropout trace if on.
static VALUE playback_write_frames(struct playback *p, VALUE channels, struct pb_trace *trace)
{
	check_open(p);

	Check_Type(channels, T_ARRAY);
	long count = RARRAY_LEN(channels);
	if (count != p->in_channels) {
		rb_raise(rb_eArgError, "Expected %d channels, got %ld", p->in_channels, count);
	}

	// Keeps the cast arrays alive while the GVL is released
	VALUE keep = rb_ary_new_capa(count);
	const float *src[MAX_CHANNELS];
	size_t frames = 0;

	for (long c = 0; c < count; c++) {
		VALUE v = to_contiguous_sfloat(rb_ary_entry(channels, c));
		rb_ary_push(keep, v);

		size_t length = RNARRAY_SHAPE(v)[0];
		if (c == 0) {
			frames = length;
		} else if (length != frames) {
			rb_raise(rb_eArgError, "Channel %ld has %zu samples; channel 0 has %zu", c, length, frames);
		}

		src[c] = (const float *)(nary_get_pointer_for_read(v) + nary_get_offset(v));
	}

	// Interleave (fanning out mono) into the writer's scratch buffer
	size_t out_ch = p->out_channels;
	grow_buffer(&p->in_buf, &p->in_cap, frames, out_ch);
	for (size_t i = 0; i < frames; i++) {
		float *dst = p->in_buf + i * out_ch;
		for (size_t c = 0; c < out_ch; c++) {
			dst[c] = src[p->in_channels == 1 ? 0 : c][i];
		}
	}

	RB_GC_GUARD(keep);

	if (p->src == NULL) {
		push_frames(p, p->in_buf, frames, trace);
		return SIZET2NUM(frames);
	}

	// Resample to the device's rate, a chunk of output at a time
	size_t out_cap = (size_t)ceil(frames * p->src_ratio) + 64;
	grow_buffer(&p->out_buf, &p->out_cap, out_cap, out_ch);

	size_t used = 0;
	while (used < frames) {
		SRC_DATA data = {
			.data_in = p->in_buf + used * out_ch,
			.input_frames = frames - used,
			.data_out = p->out_buf,
			.output_frames = p->out_cap,
			.src_ratio = p->src_ratio,
			.end_of_input = 0,
		};

		int error = src_process(p->src, &data);
		if (error) {
			rb_raise(cError, "Resampling failed: %s", src_strerror(error));
		}

		used += data.input_frames_used;
		push_frames(p, p->out_buf, data.output_frames_gen, trace);

		if (data.input_frames_used == 0 && data.output_frames_gen == 0) {
			break; // libsamplerate wants more input than it has
		}
	}

	return SIZET2NUM(frames);
}

/*
 * call-seq:
 *   playback.write([channel_narray, ...]) -> frames
 *
 * Queues one NArray per input channel (all the same length) for playback,
 * waiting without the GVL while the queue is full.  Raises IOError if the
 * output is closed, or FastAudio::Error if the device stopped.  A new
 * playback starts playing what was written once the queue first holds
 * #queue_limit frames, #end_stream marks the end, or the device has
 * waited #queue_limit frames since the first write (whichever comes
 * first), so the first buffers have the whole queue's margin.
 */
static VALUE playback_write(VALUE self, VALUE channels)
{
	struct playback *p = get_playback(self);
	struct pb_trace *trace = pb_trace_on(p);
	if (trace == NULL) {
		return playback_write_frames(p, channels, NULL);
	}

	pb_trace_write_start(p, trace);
	size_t wp = atomic_load_explicit(&p->write_pos, memory_order_relaxed);
	VALUE result = playback_write_frames(p, channels, trace);
	pb_trace_write_end(trace, atomic_load_explicit(&p->write_pos, memory_order_relaxed) - wp);
	return result;
}

/*
 * call-seq:
 *   playback.close -> nil
 *
 * Stops and closes the device.  A writer waiting in another thread raises
 * IOError.  Safe to call more than once.
 */
static VALUE playback_close(VALUE self)
{
	struct playback *p = get_playback(self);

	if (atomic_exchange(&p->open, 0) || p->device_ready || p->context_ready || p->info.ready) {
		playback_release_device(p);

		if (p->pid == getpid()) {
			playback_wake_writer(p);
		}
	}

	return Qnil;
}

static VALUE playback_closed(VALUE self)
{
	return atomic_load(&get_playback(self)->open) ? Qfalse : Qtrue;
}

/*
 * call-seq:
 *   playback.stopped? -> true or false
 *
 * True if the device stopped by itself (unplugged, its server gone, or the
 * JACK server dropped the shared client): #write raises FastAudio::Error,
 * and only a new playback plays again (MB::Sound::Reconnector).
 */
static VALUE playback_stopped(VALUE self)
{
	return atomic_load(&get_playback(self)->stopped) ? Qtrue : Qfalse;
}

/*
 * call-seq:
 *   playback.stalled? -> true or false
 *
 * True if the device stopped pulling while the writer waited for room, for
 * #stall_timeout seconds (miniaudio devices; #stopped? is true too).
 */
static VALUE playback_stalled(VALUE self)
{
	return atomic_load(&get_playback(self)->stalled) ? Qtrue : Qfalse;
}

/*
 * call-seq:
 *   playback.stall_timeout -> Float
 *
 * Seconds a writer waits for room without the device pulling before the
 * device counts as stopped (#stalled?; miniaudio devices only, 5 by
 * default).
 */
static VALUE playback_stall_timeout(VALUE self)
{
	return DBL2NUM(atomic_load(&get_playback(self)->stall_ns) / 1e9);
}

/*
 * call-seq:
 *   playback.stall_timeout = seconds
 *
 * Sets #stall_timeout (0 turns the check off).
 */
static VALUE playback_set_stall_timeout(VALUE self, VALUE seconds)
{
	double s = NUM2DBL(seconds);
	if (!(s >= 0)) {
		rb_raise(rb_eArgError, "Stall timeout must be 0 or more seconds (got %f)", s);
	}
	atomic_store(&get_playback(self)->stall_ns, (int64_t)(s * 1e9));
	return seconds;
}

/*
 * call-seq:
 *   playback.hold_device = true or false
 *
 * For specs: while true, a miniaudio device's callback plays silence
 * without taking anything from the queue, like a device whose driver
 * stopped pulling (see #stall_timeout).  One relaxed load per callback
 * while false.
 */
static VALUE playback_set_hold_device(VALUE self, VALUE on)
{
	atomic_store(&get_playback(self)->hold_device, RTEST(on) ? 1 : 0);
	return on;
}

/*
 * call-seq:
 *   playback.stop_device -> nil
 *
 * For specs: stops the device as if it was unplugged (miniaudio stops it,
 * and its notification marks the playback stopped; a JACK playback is
 * marked as by a server that went away).
 */
static VALUE playback_stop_device(VALUE self)
{
	struct playback *p = get_playback(self);
	if (p->pid == getpid() && atomic_load(&p->open)) {
		if (p->jack) {
			playback_stop(p);
		} else if (p->device_ready) {
			ma_device_stop(&p->device);
			playback_stop(p); // (backends that don't send the notification for a stop asked for)
		}
	}
	return Qnil;
}

// The open device's properties, raising if it's closed.
static struct dev_info *open_device(VALUE self)
{
	struct playback *p = get_playback(self);
	if (!p->info.ready) {
		rb_raise(rb_eIOError, "This output is closed");
	}
	return &p->info;
}

/* The sample rate #write's audio is at (resampled to #device_rate if they differ). */
static VALUE playback_sample_rate(VALUE self)
{
	open_device(self);
	return UINT2NUM(get_playback(self)->input_rate);
}

/* The sample rate the device runs at. */
static VALUE playback_device_rate(VALUE self)
{
	return UINT2NUM(open_device(self)->rate);
}

/* True if #write resamples to the device's rate. */
static VALUE playback_resampling(VALUE self)
{
	return get_playback(self)->src ? Qtrue : Qfalse;
}

/* The device's period (callback size) in frames. */
static VALUE playback_period(VALUE self)
{
	return UINT2NUM(open_device(self)->period);
}

/*
 * call-seq: playback.period = frames
 *
 * For JACK playbacks: the server's new period (after a buffer size change,
 * FastAudio.jack_period_changes).  Keeps the queue at least two periods
 * (raising #max_queue too, as far as the ring holds a period more), and
 * #period, #queue_limit= and the queue's floor follow it.  Returns the
 * queue limit.  Call from the writing thread.
 */
static VALUE playback_set_period(VALUE self, VALUE frames)
{
	struct playback *p = get_playback(self);
	struct dev_info *info = open_device(self);
	size_t n = NUM2SIZET(frames);
	if (!p->jack) {
		rb_raise(rb_eArgError, "Only a JACK playback follows the server's period");
	}
	if (n == 0 || n >= p->capacity / 2) {
		rb_raise(rb_eArgError, "A period of %zu frames does not fit this playback's ring (%zu frames)", n, p->capacity);
	}

	pthread_mutex_lock(&p->lock);
	info->period = (ma_uint32)n;
	size_t min = 2 * n;
	size_t room = p->capacity - n; // (a period more stays in the ring for repeated cycles)
	if (p->max_queue < min) {
		p->max_queue = min < room ? min : room;
	}
	if (p->queue_limit < min) {
		p->queue_limit = min < p->max_queue ? min : p->max_queue;
	}
	size_t limit = p->queue_limit;
	pthread_mutex_unlock(&p->lock);

	return SIZET2NUM(limit);
}

/*
 * call-seq: playback.underruns -> Integer
 *
 * Times the device ran out of queued audio (stats[:underruns], without
 * building the Hash: DeviceOutput#write reads it every write).
 */
static VALUE playback_underruns(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_playback(self)->underruns));
}

/*
 * call-seq: playback.audio_thread_scheduling -> [policy, value] or nil
 *
 * The scheduling of the thread that pulls this playback's audio (JACK's
 * process thread, from libjack under jackd or PipeWire, or miniaudio's
 * device thread; CoreAudio's I/O thread on macOS), read from inside its
 * callback, in FastAudio.thread_scheduling's form: [:fifo, 88], [:rr, 20],
 * or [:other, nice] (also :batch, :idle) on Linux; [:time_constraint,
 * constraint_us] or [:qos, class] on macOS.  nil before the first
 * callback.  Read again every 1024 callbacks, since a sound server may
 * raise the thread after it starts.
 */
static VALUE playback_audio_thread_scheduling(VALUE self)
{
	return mb_sched_to_ruby(atomic_load_explicit(&get_playback(self)->audio_sched, memory_order_relaxed));
}

/* The number of periods in the device's own buffer. */
static VALUE playback_periods(VALUE self)
{
	return UINT2NUM(open_device(self)->periods);
}

/* The name of the device. */
static VALUE playback_device_name(VALUE self)
{
	return rb_utf8_str_new_cstr(open_device(self)->name);
}

/* The backend in use, as a Symbol (e.g. :coreaudio, :jack). */
static VALUE playback_backend(VALUE self)
{
	return open_device(self)->backend;
}

/* The JACK port names (client:port), or nil for a miniaudio device. */
static VALUE playback_jack_ports(VALUE self)
{
	struct playback *p = get_playback(self);
	return p->jack && p->info.ready ? jack_port_names(&p->unit) : Qnil;
}

/*
 * call-seq:
 *   playback.jack_clock -> { frame_time:, read_pos:, frames_played:, write_pos: } or nil
 *
 * For outputs on JACK, where the next process cycle starts, as the latest
 * one left it: its JACK frame time (the latest cycle's
 * jack_last_frame_time plus the period, a 32-bit counter that wraps), the
 * ring's read position (frames taken from the queue since opening; see
 * #stats) and the device clock (:frames_played) there, plus the current
 * :write_pos (frames queued since opening).  Until the next underrun, ring
 * frame +x+ goes to the ports at JACK frame `frame_time + (x - read_pos)`
 * (frames already played map to where they played while the ring kept
 * up), the same time base as a JACK MIDI input event at that frame.  A
 * cycle that ran out of audio (before the first write, or an underrun)
 * leaves the next queued frame at the next cycle's start.  While a new
 * playback's first frames wait for its start (see #write), cycles play
 * silence and the map is only a prediction.  nil for miniaudio
 * devices, before the first cycle, and once closed.
 */
static VALUE playback_jack_clock(VALUE self)
{
	struct playback *p = get_playback(self);
	if (!p->jack || !p->info.ready) {
		return Qnil;
	}

	unsigned s1, s2;
	uint32_t frame;
	size_t read_pos, played;
	do {
		s1 = atomic_load_explicit(&p->jack_seq, memory_order_acquire);
		frame = atomic_load_explicit(&p->jack_frame, memory_order_relaxed);
		read_pos = atomic_load_explicit(&p->jack_read_pos, memory_order_relaxed);
		played = atomic_load_explicit(&p->jack_played, memory_order_relaxed);
		atomic_thread_fence(memory_order_acquire);
		s2 = atomic_load_explicit(&p->jack_seq, memory_order_relaxed);
	} while ((s1 & 1) || s1 != s2);

	if (s1 == 0) {
		return Qnil;
	}

	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("frame_time")), UINT2NUM(frame));
	rb_hash_aset(h, ID2SYM(rb_intern("read_pos")), SIZET2NUM(read_pos));
	rb_hash_aset(h, ID2SYM(rb_intern("frames_played")), SIZET2NUM(played));
	rb_hash_aset(h, ID2SYM(rb_intern("write_pos")), SIZET2NUM(atomic_load(&p->write_pos)));
	return h;
}

/*
 * call-seq:
 *   playback.jack_frame_of(ahead) -> Integer or nil
 *
 * The JACK frame time (32 bits, wrapping) at which the frame +ahead+
 * frames past the ring's current write position (the next frame #write
 * queues is 0; negative for frames already queued) reaches the ports, by
 * the latest cycle's mapping (see #jack_clock; exact until the next
 * underrun).  For JackMIDIOutput#write_at, so MIDI leaves with the audio
 * of the same frame.  Allocates nothing.  nil for miniaudio devices,
 * before the first cycle, and once closed.
 */
static VALUE playback_jack_frame_of(VALUE self, VALUE ahead)
{
	struct playback *p = get_playback(self);
	if (!p->jack || !p->info.ready) {
		return Qnil;
	}
	long long offset = NUM2LL(ahead);

	unsigned s1, s2;
	uint32_t frame;
	size_t read_pos;
	do {
		s1 = atomic_load_explicit(&p->jack_seq, memory_order_acquire);
		frame = atomic_load_explicit(&p->jack_frame, memory_order_relaxed);
		read_pos = atomic_load_explicit(&p->jack_read_pos, memory_order_relaxed);
		atomic_thread_fence(memory_order_acquire);
		s2 = atomic_load_explicit(&p->jack_seq, memory_order_relaxed);
	} while ((s1 & 1) || s1 != s2);
	if (s1 == 0) {
		return Qnil;
	}

	size_t write_pos = atomic_load(&p->write_pos);
	uint32_t result = frame + (uint32_t)(write_pos - read_pos) + (uint32_t)offset;
	return UINT2NUM(result);
}

/* The number of channels sent to the device. */
static VALUE playback_device_channels(VALUE self)
{
	return INT2NUM(get_playback(self)->out_channels);
}

/* The most frames #write queues ahead of the device. */
static VALUE playback_queue_limit(VALUE self)
{
	return SIZET2NUM(get_playback(self)->queue_limit);
}

/* The largest queue limit #queue_limit= accepts (in device frames). */
static VALUE playback_max_queue(VALUE self)
{
	return SIZET2NUM(get_playback(self)->max_queue);
}

/*
 * call-seq:
 *   playback.queue_limit = frames
 *
 * Changes how many frames (at the device's rate) #write queues ahead of
 * the device, from two device periods up to #max_queue (e.g. to add
 * latency after underruns).  Call from the writing thread.
 */
static VALUE playback_set_queue_limit(VALUE self, VALUE frames)
{
	struct playback *p = get_playback(self);
	size_t n = NUM2SIZET(frames);
	size_t min = 2 * (size_t)open_device(self)->period;

	if (n < min) {
		n = min;
	}
	if (n > p->max_queue) {
		n = p->max_queue;
	}

	pthread_mutex_lock(&p->lock);
	p->queue_limit = n;
	pthread_mutex_unlock(&p->lock);

	return SIZET2NUM(n);
}

/*
 * call-seq:
 *   playback.stats -> { queued:, frames_written:, frames_played:, underruns:, max_callback:, repeated:, concealed:, concealed_gaps: }
 *
 * :queued frames are waiting to play; :frames_played counts every frame the
 * device has played since opening, including silence (the device clock);
 * :underruns counts the times the queue ran out while the device needed
 * audio (once per gap, so a pause between sounds counts once); :repeated
 * counts JACK cycles an asynchronous server ran twice for this client
 * (#repeated), which played their period once; :concealed counts device
 * frames filled by underrun concealment (including its faded tail) and
 * :concealed_gaps the gaps it filled (see mb_conceal.h).
 */
static VALUE playback_stats(VALUE self)
{
	struct playback *p = get_playback(self);
	size_t wp = atomic_load(&p->write_pos);
	size_t rp = atomic_load(&p->read_pos);

	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("queued")), SIZET2NUM(wp - rp));
	rb_hash_aset(h, ID2SYM(rb_intern("frames_written")), SIZET2NUM(wp));
	rb_hash_aset(h, ID2SYM(rb_intern("frames_played")), SIZET2NUM(atomic_load(&p->frames_played)));
	rb_hash_aset(h, ID2SYM(rb_intern("underruns")), SIZET2NUM(atomic_load(&p->underruns)));
	rb_hash_aset(h, ID2SYM(rb_intern("max_callback")), SIZET2NUM(atomic_load(&p->max_callback)));
	rb_hash_aset(h, ID2SYM(rb_intern("repeated")), SIZET2NUM(atomic_load(&p->jack_repeated)));
	rb_hash_aset(h, ID2SYM(rb_intern("concealed")), SIZET2NUM(atomic_load(&p->concealed_frames)));
	rb_hash_aset(h, ID2SYM(rb_intern("concealed_gaps")), SIZET2NUM(atomic_load(&p->concealed_gaps)));

	return h;
}

/*
 * call-seq:
 *   playback.trace_start(writes = 8192, gaps = 1024) -> true
 *
 * Starts the dropout trace (MB::Sound::DropoutProbe): from now on every
 * #write and every counted underrun pushes a record into a ring of
 * +writes+ (or +gaps+) records (rounded up to powers of two), which
 * #trace_drain empties.  Allocates the rings on the first call; later calls
 * turn the trace on again with them (records left are kept).  The writer
 * and the device thread only read clocks and store numbers.
 */
static VALUE playback_trace_start(int argc, VALUE *argv, VALUE self)
{
	struct playback *p = get_playback(self);
	VALUE writes, gaps;
	rb_scan_args(argc, argv, "02", &writes, &gaps);

	struct pb_trace *t = atomic_load(&p->trace);
	if (t == NULL) {
		long nw = NIL_P(writes) ? 8192 : NUM2LONG(writes);
		long ng = NIL_P(gaps) ? 1024 : NUM2LONG(gaps);
		if (nw < 1 || nw > (1L << 24) || ng < 1 || ng > (1L << 24)) {
			rb_raise(rb_eArgError, "Trace rings hold 1 to 16777216 records (got %ld writes, %ld gaps)", nw, ng);
		}

		t = calloc(1, sizeof(*t));
		if (t == NULL) {
			rb_raise(rb_eNoMemError, "Could not allocate the dropout trace");
		}
		t->write_cap = pb_trace_pow2((size_t)nw);
		t->gap_cap = pb_trace_pow2((size_t)ng);
		t->writes = calloc(t->write_cap, sizeof(*t->writes));
		t->gaps = calloc(t->gap_cap, sizeof(*t->gaps));
		if (t->writes == NULL || t->gaps == NULL) {
			pb_trace_free(t);
			rb_raise(rb_eNoMemError, "Could not allocate the dropout trace");
		}
		if (p->info.ready && p->info.rate > 0) {
			t->period_ns = (int64_t)p->info.period * 1000000000LL / (int64_t)p->info.rate;
		}
		atomic_store(&t->on, 1);
		atomic_store_explicit(&p->trace, t, memory_order_release);
	} else {
		atomic_store(&t->on, 1);
	}

	return Qtrue;
}

// playback.trace_stop -> nil: turns the dropout trace off (its records stay
// for #trace_drain).
static VALUE playback_trace_stop(VALUE self)
{
	struct pb_trace *t = atomic_load(&get_playback(self)->trace);
	if (t != NULL) {
		atomic_store(&t->on, 0);
	}
	return Qnil;
}

// playback.trace? -> true while the dropout trace is on.
static VALUE playback_trace_p(VALUE self)
{
	return pb_trace_on(get_playback(self)) ? Qtrue : Qfalse;
}

static VALUE pb_trace_row(const int64_t *v, int n)
{
	VALUE row = rb_ary_new_capa(n);
	for (int i = 0; i < n; i++) {
		rb_ary_push(row, LL2NUM(v[i]));
	}
	return row;
}

/*
 * call-seq:
 *   playback.trace_drain -> [writes, gaps]
 *
 * Empties the dropout trace's rings: +writes+ is an Array of
 * [enter_ns, exit_ns, wait_ns, room_ns, back_ns, pull_ns, cpu_enter_ns,
 * cpu_exit_ns, queued, queue_limit, frames] (times CLOCK_MONOTONIC ns,
 * frames at the device rate; room_ns, back_ns, pull_ns 0 for a write that
 * didn't wait), +gaps+ of [start_ns, end_ns, since_ns, frames, available,
 * short_frames, pulls, queue_limit, write_pos, underrun, late_ns,
 * late_at_ns] (late_ns the longest time between two device pulls in the
 * 250 ms before the gap, at late_at_ns; see
 * MB::Sound::DropoutProbe).  Empty Arrays before #trace_start.
 */
static VALUE playback_trace_drain(VALUE self)
{
	struct pb_trace *t = atomic_load(&get_playback(self)->trace);
	VALUE writes = rb_ary_new();
	VALUE gaps = rb_ary_new();
	if (t != NULL) {
		size_t head = atomic_load_explicit(&t->write_head, memory_order_acquire);
		size_t tail = atomic_load_explicit(&t->write_tail, memory_order_relaxed);
		for (; tail != head; tail++) {
			struct pb_trace_write w = t->writes[tail & (t->write_cap - 1)];
			int64_t v[PB_TRACE_WRITE_FIELDS] = {
				w.enter_ns, w.exit_ns, w.wait_ns, w.room_ns, w.back_ns, w.pull_ns,
				w.cpu_enter_ns, w.cpu_exit_ns, w.queued, w.queue_limit, w.frames,
			};
			rb_ary_push(writes, pb_trace_row(v, PB_TRACE_WRITE_FIELDS));
		}
		atomic_store_explicit(&t->write_tail, tail, memory_order_release);

		head = atomic_load_explicit(&t->gap_head, memory_order_acquire);
		tail = atomic_load_explicit(&t->gap_tail, memory_order_relaxed);
		for (; tail != head; tail++) {
			struct pb_trace_gap g = t->gaps[tail & (t->gap_cap - 1)];
			int64_t v[PB_TRACE_GAP_FIELDS] = {
				g.start_ns, g.end_ns, g.since_ns, g.frames, g.available,
				g.short_frames, g.pulls, g.queue_limit, g.write_pos, g.underrun,
				g.late_ns, g.late_at_ns,
			};
			rb_ary_push(gaps, pb_trace_row(v, PB_TRACE_GAP_FIELDS));
		}
		atomic_store_explicit(&t->gap_tail, tail, memory_order_release);
	}
	return rb_assoc_new(writes, gaps);
}

/*
 * call-seq:
 *   playback.trace_stats -> { on:, write_lost:, gap_lost:, pulls:, late_pulls:, max_pull_gap_ns:, last_pull_ns:, period_ns:, gap_open: }
 *
 * The dropout trace's counters (nil before #trace_start): records dropped
 * because a ring was full, the device pulls traced, those that came more
 * than twice the device period after the one before, the longest time
 * between two pulls, the latest pull's time, and whether a gap is still
 * open (its record is pushed when it ends).
 */
static VALUE playback_trace_stats(VALUE self)
{
	struct pb_trace *t = atomic_load(&get_playback(self)->trace);
	if (t == NULL) {
		return Qnil;
	}
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("on")), atomic_load(&t->on) ? Qtrue : Qfalse);
	rb_hash_aset(h, ID2SYM(rb_intern("write_lost")), SIZET2NUM(atomic_load(&t->write_lost)));
	rb_hash_aset(h, ID2SYM(rb_intern("gap_lost")), SIZET2NUM(atomic_load(&t->gap_lost)));
	rb_hash_aset(h, ID2SYM(rb_intern("pulls")), SIZET2NUM(atomic_load(&t->pulls)));
	rb_hash_aset(h, ID2SYM(rb_intern("late_pulls")), SIZET2NUM(atomic_load(&t->late_pulls)));
	rb_hash_aset(h, ID2SYM(rb_intern("max_pull_gap_ns")), LL2NUM(atomic_load(&t->max_since_ns)));
	rb_hash_aset(h, ID2SYM(rb_intern("last_pull_ns")), LL2NUM(atomic_load(&t->last_pull_ns)));
	rb_hash_aset(h, ID2SYM(rb_intern("period_ns")), LL2NUM(t->period_ns));
	rb_hash_aset(h, ID2SYM(rb_intern("gap_open")), t->gap_open ? Qtrue : Qfalse);
	return h;
}

/*
 * call-seq:
 *   playback.end_stream -> frames_written
 *
 * Marks the audio written so far as the end of the stream: if the queue
 * runs dry right after it (nothing more was written), the gap is intended
 * and isn't concealed (a concealment already running fades out over the
 * settings' :quiet_fade).  Writing more clears the mark.  Underruns are
 * still counted.
 */
static VALUE playback_end_stream(VALUE self)
{
	struct playback *p = get_playback(self);
	size_t wp = atomic_load(&p->write_pos);
	atomic_store(&p->quiet_pos, wp);
	return SIZET2NUM(wp);
}

/*
 * The JACK cycles an asynchronous server ran twice for this output, which
 * wrote their period again instead of losing it (stats[:repeated], without
 * allocating a Hash; DeviceOutput checks it on every write).
 */
static VALUE playback_repeated(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_playback(self)->jack_repeated));
}

/*
 * call-seq:
 *   playback.captured -> String or nil
 *
 * The interleaved 32-bit float frames played so far, up to the
 * +capture_frames+ given to new (nil if 0).  For specs.
 */
static VALUE playback_captured(VALUE self)
{
	struct playback *p = get_playback(self);
	if (p->capture == NULL) {
		return Qnil;
	}

	size_t length = atomic_load_explicit(&p->capture_length, memory_order_acquire);
	return rb_str_new((const char *)p->capture, length * p->out_channels * sizeof(float));
}

/* Concealer (the concealment kernel without a device, for specs) ---------- */

struct concealer {
	struct mb_conceal c;
	int ready;
};

static void concealer_free(void *ptr)
{
	struct concealer *k = ptr;
	mb_conceal_free(&k->c);
	free(k);
}

static size_t concealer_memsize(const void *ptr)
{
	const struct concealer *k = ptr;
	return sizeof(*k) + k->c.cap * k->c.ch * sizeof(float);
}

static const rb_data_type_t concealer_type = {
	.wrap_struct_name = "MB::Sound::FastAudio::Concealer",
	.function = {
		.dmark = NULL,
		.dfree = concealer_free,
		.dsize = concealer_memsize,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static VALUE concealer_alloc(VALUE klass)
{
	struct concealer *k = calloc(1, sizeof(struct concealer));
	if (k == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate a concealer");
	}
	return TypedData_Wrap_Struct(klass, &concealer_type, k);
}

static struct concealer *get_concealer(VALUE self)
{
	struct concealer *k;
	TypedData_Get_Struct(self, struct concealer, &concealer_type, k);
	if (!k->ready) {
		rb_raise(cError, "Concealer was not initialized");
	}
	return k;
}

/*
 * call-seq:
 *   Concealer.new(channels, rate, settings)
 *
 * The device thread's underrun concealment (mb_conceal.h) on its own, for
 * comparing with MB::Sound::Concealment::Reference.  +settings+ as for
 * Playback.new.
 */
static VALUE concealer_initialize(VALUE self, VALUE channels, VALUE rate, VALUE settings)
{
	struct concealer *k;
	TypedData_Get_Struct(self, struct concealer, &concealer_type, k);
	if (k->ready) {
		rb_raise(cError, "Concealer is already initialized");
	}

	int ch = NUM2INT(channels);
	if (ch < 1 || ch > MB_CONCEAL_MAX_CHANNELS) {
		rb_raise(rb_eArgError, "Channels must be 1..%d (got %d)", MB_CONCEAL_MAX_CHANNELS, ch);
	}
	double r = NUM2DBL(rate);
	if (!(r >= 1000 && r <= 768000)) {
		rb_raise(rb_eArgError, "Rate must be 1000..768000 (got %f)", r);
	}

	struct mb_conceal_settings s;
	conceal_settings_from(settings, &s);
	if (mb_conceal_init(&k->c, &s, ch, r) != 0) {
		rb_raise(rb_eNoMemError, "Could not allocate the concealment history");
	}
	k->ready = 1;
	return self;
}

/*
 * call-seq:
 *   concealer.pull(queued, frames, quiet) -> [String, Integer]
 *
 * One device pull as Playback makes it: +queued+ is a String of
 * interleaved 32-bit floats (everything the ring holds, any length); the
 * pull takes what mb_conceal_take allows (while concealing, none until the
 * grains have landed on it).  +quiet+ as if the writer had called
 * Playback#end_stream.  Returns the +frames+ frames played and how many
 * queued frames were taken.
 */
static VALUE concealer_pull(VALUE self, VALUE queued, VALUE frames_value, VALUE quiet)
{
	struct concealer *k = get_concealer(self);
	StringValue(queued);
	size_t ch = k->c.ch;
	size_t bytes = RSTRING_LEN(queued);
	if (bytes % (ch * sizeof(float)) != 0) {
		rb_raise(rb_eArgError, "Queued audio must be whole frames of %zu floats", ch);
	}
	size_t available = bytes / (ch * sizeof(float));
	size_t frames = NUM2SIZET(frames_value);
	size_t count = mb_conceal_take(&k->c, available, frames);

	VALUE out = rb_str_new(NULL, frames * ch * sizeof(float));
	float *o = (float *)RSTRING_PTR(out);
	memcpy(o, RSTRING_PTR(queued), count * ch * sizeof(float));
	memset(o + count * ch, 0, (frames - count) * ch * sizeof(float));
	mb_conceal_process(&k->c, o, frames, count, RTEST(quiet));
	return rb_ary_new_from_args(2, out, SIZET2NUM(count));
}

/* The concealment state, for specs. */
static VALUE concealer_state(VALUE self)
{
	struct concealer *k = get_concealer(self);
	struct mb_conceal *c = &k->c;
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("active")), c->active ? Qtrue : Qfalse);
	rb_hash_aset(h, ID2SYM(rb_intern("faded")), c->faded ? Qtrue : Qfalse);
	rb_hash_aset(h, ID2SYM(rb_intern("landing")), INT2NUM(c->landing));
	rb_hash_aset(h, ID2SYM(rb_intern("land_left")), SIZET2NUM(c->land_left));
	rb_hash_aset(h, ID2SYM(rb_intern("gain")), DBL2NUM(c->gain));
	rb_hash_aset(h, ID2SYM(rb_intern("total")), ULL2NUM(c->total));
	rb_hash_aset(h, ID2SYM(rb_intern("draws")), ULL2NUM(c->draws));
	rb_hash_aset(h, ID2SYM(rb_intern("frames")), ULL2NUM(c->frames));
	rb_hash_aset(h, ID2SYM(rb_intern("events")), ULL2NUM(c->events));
	rb_hash_aset(h, ID2SYM(rb_intern("grain")), c->active ? rb_ary_new_from_args(3, ULL2NUM(c->t0 - c->cur.src), SIZET2NUM(c->cur.len), SIZET2NUM(c->cur.i)) : Qnil);
	return h;
}

static uint64_t concealer_now_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000000ULL + ts.tv_nsec;
}

/*
 * call-seq:
 *   concealer.benchmark(frames, cycles) -> { steady:, entry:, concealing:, returning: }
 *
 * Times the kernel's pulls of +frames+ frames over +cycles+ cycles of a
 * stutter (pulls of real audio, then a gap of four pulls, then real audio
 * again), each a Hash of :mean_ns and :max_ns per pull: :steady pulls (all
 * real, only the history copy), :entry (the first gap pull: the match
 * search), :concealing (the rest of the gap), :returning (the first pull
 * with audio queued after it: planning the landing, with its alignment
 * search, and its first frames).  For measuring the device thread's
 * added cost (design/notes/audio_io.md, "Underrun concealment").
 */
static VALUE concealer_benchmark(VALUE self, VALUE frames_value, VALUE cycles_value)
{
	struct concealer *k = get_concealer(self);
	size_t frames = NUM2SIZET(frames_value);
	long cycles = NUM2LONG(cycles_value);
	size_t ch = k->c.ch;
	if (frames < 1 || frames > 65536 || cycles < 1) {
		rb_raise(rb_eArgError, "Need 1..65536 frames and at least one cycle");
	}

	float *buf = malloc(frames * ch * sizeof(float));
	if (buf == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate the benchmark buffer");
	}

	// Pulls per cycle: enough real audio to finish the crossfade back and
	// refill the history, then the gap
	size_t real_pulls = (k->c.history + k->c.land_frames + 2 * k->c.align_search) / frames + 2;
	uint64_t sum[4] = { 0 }, max[4] = { 0 }, n[4] = { 0 };
	uint64_t phase = 0;
	for (long cy = 0; cy < cycles; cy++) {
		for (size_t pull = 0; pull < real_pulls + 4; pull++) {
			int gap = pull >= real_pulls;
			int kind = gap ? (pull == real_pulls ? 1 : 2) : (pull == 0 && cy > 0 ? 3 : 0);
			size_t count = gap ? 0 : frames;
			for (size_t i = 0; i < count; i++, phase++) {
				for (size_t c = 0; c < ch; c++) {
					buf[i * ch + c] = (float)(0.5 * sin(phase * 0.0313 + c) + 0.2 * sin(phase * 0.1171));
				}
			}
			memset(buf + count * ch, 0, (frames - count) * ch * sizeof(float));

			uint64_t t0 = concealer_now_ns();
			size_t taken = mb_conceal_take(&k->c, count, frames);
			memset(buf + taken * ch, 0, (frames - taken) * ch * sizeof(float));
			mb_conceal_process(&k->c, buf, frames, taken, 0);
			uint64_t dt = concealer_now_ns() - t0;
			sum[kind] += dt;
			n[kind]++;
			if (dt > max[kind]) {
				max[kind] = dt;
			}
		}
	}
	free(buf);

	const char *names[4] = { "steady", "entry", "concealing", "returning" };
	VALUE h = rb_hash_new();
	for (int i = 0; i < 4; i++) {
		VALUE r = rb_hash_new();
		rb_hash_aset(r, ID2SYM(rb_intern("mean_ns")), DBL2NUM(n[i] ? (double)sum[i] / n[i] : 0.0));
		rb_hash_aset(r, ID2SYM(rb_intern("max_ns")), ULL2NUM(max[i]));
		rb_hash_aset(r, ID2SYM(rb_intern("pulls")), ULL2NUM(n[i]));
		rb_hash_aset(h, ID2SYM(rb_intern(names[i])), r);
	}
	return h;
}

static void init_concealer(VALUE fast_audio)
{
	VALUE k = rb_define_class_under(fast_audio, "Concealer", rb_cObject);
	rb_define_alloc_func(k, concealer_alloc);
	rb_define_method(k, "initialize", concealer_initialize, 3);
	rb_define_method(k, "pull", concealer_pull, 3);
	rb_define_method(k, "state", concealer_state, 0);
	rb_define_method(k, "benchmark", concealer_benchmark, 2);
}

/* Capture ------------------------------------------------------------------ */

// The capture side mirrors playback: miniaudio's device thread copies
// captured frames into a ring (the producer), and Ruby's #read waits
// without the GVL until enough have arrived (the consumer), resampling
// from the device's rate if it differs from the rate Ruby asked for.
struct capture {
	float *data; // interleaved device frames
	size_t capacity; // frames, a power of two
	size_t queue_limit; // most frames kept waiting; older ones are skipped
	int channels;
	_Atomic size_t write_pos; // owned by the callback
	_Atomic size_t read_pos; // owned by the reader

	_Atomic size_t frames_captured; // device clock in frames
	_Atomic size_t overruns; // callbacks that found the ring full (frames lost)
	size_t skipped; // frames the reader skipped to keep the latency down
	int test_pattern; // write a counting pattern instead of the device's audio
	size_t pattern_frame;

	_Atomic int open;
	_Atomic int stopped;
	pid_t pid;

	pthread_mutex_t lock;
	pthread_cond_t ready;
	int interrupted;

	ma_context context;
	ma_device device;
	int context_ready;
	int device_ready;

	struct dev_info info; // see dev_info
	int jack; // ports on the shared JACK client instead of a miniaudio device
	struct mb_jack_unit unit;

	// JACK only: cycles an asynchronous server ran twice, captured once (see
	// capture_jack_process), and the last cycle's frame time (process
	// thread only; jack_cycled is set after the first cycle)
	_Atomic size_t jack_repeated;
	uint32_t jack_frame;
	int jack_cycled;

	ma_uint32 output_rate; // the rate #read returns
	SRC_STATE *src;
	double src_ratio; // output rate / device rate

	// Reader scratch: device frames taken from the ring, and frames ready
	// to return (resampled if needed)
	float *in_buf;
	size_t in_cap;
	float *pending;
	size_t pending_cap;
	size_t pending_count;
};

static void capture_release_device(struct capture *c)
{
	c->info.ready = 0;

	if (c->pid != getpid()) {
		c->device_ready = 0;
		c->context_ready = 0;
		return;
	}

	if (c->jack) {
		mb_jack_detach(&c->unit);
	}

	if (c->device_ready) {
		ma_device_uninit(&c->device);
		c->device_ready = 0;
	}

	if (c->context_ready) {
		ma_context_uninit(&c->context);
		c->context_ready = 0;
	}
}

static void capture_wake_reader(struct capture *c)
{
	pthread_mutex_lock(&c->lock);
	c->interrupted = 1;
	pthread_cond_broadcast(&c->ready);
	pthread_mutex_unlock(&c->lock);
}

static void capture_free(void *ptr)
{
	struct capture *c = ptr;

	atomic_store(&c->open, 0);
	capture_release_device(c);

	free(c->data);
	free(c->in_buf);
	free(c->pending);
	if (c->src != NULL) {
		src_delete(c->src);
	}

	if (c->pid == getpid()) {
		pthread_cond_destroy(&c->ready);
		pthread_mutex_destroy(&c->lock);
	}

	free(c);
}

static size_t capture_memsize(const void *ptr)
{
	const struct capture *c = ptr;
	return sizeof(*c) + (c->capacity + c->in_cap + c->pending_cap) * c->channels * sizeof(float);
}

static const rb_data_type_t capture_type = {
	.wrap_struct_name = "MB::Sound::FastAudio::Capture",
	.function = {
		.dmark = NULL,
		.dfree = capture_free,
		.dsize = capture_memsize,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static struct capture *get_capture(VALUE self)
{
	struct capture *c;
	TypedData_Get_Struct(self, struct capture, &capture_type, c);
	if (c->data == NULL) {
		rb_raise(cError, "Capture was not initialized");
	}
	return c;
}

// Adds +frames+ interleaved frames from +in+ to the ring, for miniaudio's
// device thread or JACK's.  Realtime safe: no Ruby, no allocation, no
// blocking locks.
static void capture_push(struct capture *c, const float *in, size_t frames)
{
	size_t ch = c->channels;
	size_t mask = c->capacity - 1;

	size_t wp = atomic_load_explicit(&c->write_pos, memory_order_relaxed);
	size_t rp = atomic_load_explicit(&c->read_pos, memory_order_acquire);
	size_t room = c->capacity - (wp - rp);
	size_t count = frames;
	if (count > room) {
		// The reader fell far behind; drop what doesn't fit
		atomic_fetch_add_explicit(&c->overruns, 1, memory_order_relaxed);
		count = room;
	}

	for (size_t i = 0; i < count; i++) {
		float *dst = c->data + ((wp + i) & mask) * ch;
		if (c->test_pattern) {
			// Frame number modulo 4096, scaled to -1..1, plus a channel offset
			float v = (float)((c->pattern_frame + i) % 4096) / 2048.0f - 1.0f;
			for (size_t k = 0; k < ch; k++) {
				dst[k] = v + 0.001f * k;
			}
		} else {
			memcpy(dst, in + i * ch, ch * sizeof(float));
		}
	}
	c->pattern_frame += frames;

	atomic_store_explicit(&c->write_pos, wp + count, memory_order_release);
	atomic_fetch_add_explicit(&c->frames_captured, frames, memory_order_relaxed);

	if (pthread_mutex_trylock(&c->lock) == 0) {
		pthread_cond_signal(&c->ready);
		pthread_mutex_unlock(&c->lock);
	}
}

// miniaudio's device thread
static void capture_callback(ma_device *device, void *output, const void *input, ma_uint32 frames)
{
	(void)output;
	capture_push(device->pUserData, input, frames);
}

// JACK's thread: one buffer per port to the ring's interleaved frames
//
// An asynchronous JACK server can call a late client twice in one server
// cycle (see playback_jack_process), with the cycle's frame time and port
// buffers both times; the second call's frames are the first's again, so a
// cycle with the last cycle's frame time is dropped (counted in #stats),
// leaving the device clock as it was.
static void capture_jack_process(struct mb_jack_unit *unit, uint32_t nframes)
{
	struct capture *c = unit->user;
	size_t ch = c->channels;
	const float *buffers[MB_JACK_MAX_PORTS];

	// Frame time alone tells a repeat: both calls of a repeated cycle read
	// the same port buffers, so the second's frames are the first's (a
	// fingerprint, as MIDI input uses, would cost a pass over the period
	// on every callback)
	uint32_t frame = mb_jack_last_frame_time();
	if (c->jack_cycled && frame == c->jack_frame) {
		atomic_fetch_add_explicit(&c->jack_repeated, 1, memory_order_relaxed);
		return;
	}
	c->jack_frame = frame;
	c->jack_cycled = 1;

	for (size_t k = 0; k < ch; k++) {
		buffers[k] = mb_jack_port_buffer(unit->ports[k], nframes);
	}

	for (size_t done = 0; done < nframes; done += JACK_CHUNK) {
		size_t n = nframes - done < JACK_CHUNK ? nframes - done : JACK_CHUNK;
		for (size_t i = 0; i < n; i++) {
			for (size_t k = 0; k < ch; k++) {
				jack_scratch[i * ch + k] = buffers[k][done + i];
			}
		}
		capture_push(c, jack_scratch, n);
	}
}

// Marks the input stopped and wakes the reader (from a device thread)
static void capture_stop(struct capture *c)
{
	atomic_store(&c->stopped, 1);

	if (pthread_mutex_trylock(&c->lock) == 0) {
		pthread_cond_broadcast(&c->ready);
		pthread_mutex_unlock(&c->lock);
	}
}

static void capture_jack_shutdown(struct mb_jack_unit *unit)
{
	capture_stop(unit->user);
}

static void capture_notification(const ma_device_notification *notification)
{
	if (notification->type == ma_device_notification_type_stopped) {
		capture_stop(notification->pDevice->pUserData);
	}
}

static VALUE capture_alloc(VALUE klass)
{
	struct capture *c = calloc(1, sizeof(struct capture));
	if (c == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate audio capture");
	}

	c->pid = getpid();
	pthread_mutex_init(&c->lock, NULL);
	pthread_cond_init(&c->ready, NULL);

	return TypedData_Wrap_Struct(klass, &capture_type, c);
}

struct capture_args {
	struct capture *c;
	VALUE backends;
	long device_index;
	const char *client_name;
	ma_uint32 sample_rate;
	ma_uint32 device_rate;
	ma_uint32 period;
	size_t queue;
	int resample_quality;
	VALUE jack_ports; // port names on the shared JACK client, or nil
};

static void capture_setup_queue(struct capture *c, struct capture_args *a);

static VALUE capture_open_body(VALUE arg)
{
	struct capture_args *a = (struct capture_args *)arg;
	struct capture *c = a->c;

	if (!NIL_P(a->jack_ports)) {
		c->jack = 1;
		c->unit.process = capture_jack_process;
		c->unit.shutdown = capture_jack_shutdown;
		c->unit.user = c;
		jack_register_ports(&c->unit, a->client_name, a->jack_ports, 0, 0);
		dev_info_from_jack(&c->info);
		capture_setup_queue(c, a);

		atomic_store(&c->open, 1);
		mb_jack_attach(&c->unit);
		return Qnil;
	}

	init_context(&c->context, a->backends, a->client_name);
	c->context_ready = 1;

	ma_device_id *device_id = NULL;
	if (a->device_index >= 0) {
		ma_device_info *infos;
		ma_uint32 count;
		ma_result result = ma_context_get_devices(&c->context, NULL, NULL, &infos, &count);
		if (result != MA_SUCCESS) {
			rb_raise(cError, "Could not list audio devices: %s", ma_result_description(result));
		}
		if ((ma_uint32)a->device_index >= count) {
			rb_raise(cError, "Audio input device %ld does not exist (%u capture devices)", a->device_index, count);
		}
		device_id = &infos[a->device_index].id;
	}

	ma_uint32 ask = a->device_rate ? a->device_rate : a->sample_rate;

	ma_device_config config = ma_device_config_init(ma_device_type_capture);
	config.capture.pDeviceID = device_id;
	config.capture.format = ma_format_f32;
	config.capture.channels = c->channels;
	config.sampleRate = ask;
	config.periodSizeInFrames = a->period;
	config.performanceProfile = ma_performance_profile_low_latency;
	config.dataCallback = capture_callback;
	config.notificationCallback = capture_notification;
	config.pUserData = c;

	ma_result result = ma_device_init(&c->context, &config, &c->device);
	if (result != MA_SUCCESS) {
		rb_raise(cError, "Could not open audio input device: %s", ma_result_description(result));
	}
	c->device_ready = 1;

	// Capture at the device's own rate and resample with libsamplerate
	ma_uint32 native = c->device.capture.internalSampleRate;
	if (ask != 0 && native != 0 && native != ask) {
		ma_device_uninit(&c->device);
		c->device_ready = 0;
		config.sampleRate = native;
		result = ma_device_init(&c->context, &config, &c->device);
		if (result != MA_SUCCESS) {
			rb_raise(cError, "Could not open audio input device at %u Hz: %s", native, ma_result_description(result));
		}
		c->device_ready = 1;
	}
	dev_info_from_miniaudio(&c->info, &c->device, 1);
	capture_setup_queue(c, a);

	atomic_store(&c->open, 1);
	result = ma_device_start(&c->device);
	if (result != MA_SUCCESS) {
		atomic_store(&c->open, 0);
		rb_raise(cError, "Could not start audio input device: %s", ma_result_description(result));
	}

	return Qnil;
}

// Sets up resampling and allocates the ring once the device's rate and
// period are known (c->info).
static void capture_setup_queue(struct capture *c, struct capture_args *a)
{
	ma_uint32 device_rate = c->info.rate;
	c->output_rate = device_rate;
	double ratio = 1.0;
	if (a->sample_rate != 0 && device_rate != a->sample_rate && a->resample_quality >= 0) {
		int error = 0;
		c->src = src_new(a->resample_quality, c->channels, &error);
		if (c->src == NULL) {
			rb_raise(cError, "Could not start resampling from %u to %u Hz: %s", device_rate, a->sample_rate, src_strerror(error));
		}
		c->src_ratio = (double)a->sample_rate / device_rate;
		c->output_rate = a->sample_rate;
		ratio = 1.0 / c->src_ratio;
	}

	// The queue limit was given at the output rate; keep at least two
	// device periods, and room in the ring for the callback beyond it
	size_t period = c->info.period;
	c->queue_limit = (size_t)ceil(a->queue * ratio);
	if (c->queue_limit < 2 * period) {
		c->queue_limit = 2 * period;
	}

	size_t capacity = 16;
	while (capacity < c->queue_limit * 2 + period * 4) {
		capacity <<= 1;
	}
	c->data = calloc(capacity * c->channels, sizeof(float));
	if (c->data == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate the audio input queue");
	}
	c->capacity = capacity;
}

static VALUE capture_open_rescue(VALUE arg, VALUE exception)
{
	capture_release_device(((struct capture_args *)arg)->c);
	rb_exc_raise(exception);
	return Qnil;
}

/*
 * call-seq:
 *   Capture.new(backends, device_index, client_name, channels, sample_rate,
 *               device_rate, period, queue_frames, resample_quality, test_pattern)
 *
 * Opens and starts a capture device.  +backends+, +device_index+ (into
 * FastAudio.devices' capture list, or -1 for the default), +client_name+,
 * +device_rate+, +period+, and +resample_quality+ work as for Playback.new.
 * +sample_rate+ is the rate #read returns (resampled from the device's rate
 * if it differs, unless +resample_quality+ is -1; see #sample_rate).
 * +queue_frames+ (at +sample_rate+) is the most audio kept waiting for
 * #read; when more has arrived, #read skips the oldest so live input stays
 * close to real time.  +test_pattern+ replaces the device's audio with a
 * counting pattern (frame number modulo 4096, scaled to -1..1, plus 0.001
 * per channel), for specs.
 *
 * With +jack_ports+ (an Array of port names, one per channel), the input is
 * a set of ports on the process's shared JACK client (see Playback.new).
 */
static VALUE capture_initialize(int argc, VALUE *argv, VALUE self)
{
	rb_check_arity(argc, 10, 11);
	VALUE backends = argv[0], device_index = argv[1], client_name = argv[2], channels = argv[3],
	      sample_rate = argv[4], device_rate = argv[5], period = argv[6], queue_frames = argv[7],
	      resample_quality = argv[8], test_pattern = argv[9];
	VALUE jack_ports = argc > 10 ? argv[10] : Qnil;

	struct capture *c;
	TypedData_Get_Struct(self, struct capture, &capture_type, c);
	if (c->data != NULL) {
		rb_raise(cError, "Capture is already initialized");
	}

	int ch = NUM2INT(channels);
	if (ch < 1 || ch > MAX_CHANNELS) {
		rb_raise(rb_eArgError, "Channels must be 1..%d (got %d)", MAX_CHANNELS, ch);
	}

	long queue = NUM2LONG(queue_frames);
	if (queue < 16 || queue > (1L << 24)) {
		rb_raise(rb_eArgError, "Queue size must be 16..%ld frames (got %ld)", 1L << 24, queue);
	}

	int quality = NUM2INT(resample_quality);
	if (quality < -1 || quality > SRC_LINEAR) {
		rb_raise(rb_eArgError, "Resample quality must be -1..%d (got %d)", SRC_LINEAR, quality);
	}

	if (!NIL_P(jack_ports)) {
		Check_Type(jack_ports, T_ARRAY);
		if (RARRAY_LEN(jack_ports) != ch) {
			rb_raise(rb_eArgError, "Pass one JACK port name per channel (%d, got %ld)", ch, RARRAY_LEN(jack_ports));
		}
	}

	c->channels = ch;
	c->test_pattern = RTEST(test_pattern);

	struct capture_args args = {
		.c = c,
		.backends = backends,
		.device_index = NUM2LONG(device_index),
		.client_name = StringValueCStr(client_name),
		.sample_rate = NUM2UINT(sample_rate),
		.device_rate = NUM2UINT(device_rate),
		.period = NUM2UINT(period),
		.queue = (size_t)queue,
		.resample_quality = quality,
		.jack_ports = jack_ports,
	};

	rb_rescue2(capture_open_body, (VALUE)&args, capture_open_rescue, (VALUE)&args, rb_eException, (VALUE)0);

	RB_GC_GUARD(client_name);
	RB_GC_GUARD(jack_ports);

	return self;
}

static void capture_check_open(struct capture *c)
{
	if (c->pid != getpid()) {
		rb_raise(rb_eIOError, "This audio input was opened by another process (pid %d)", (int)c->pid);
	}
	if (!atomic_load(&c->open)) {
		rb_raise(rb_eIOError, "This input is closed");
	}
	if (atomic_load(&c->stopped)) {
		rb_raise(cError, "The audio input device stopped");
	}
}

static size_t captured_frames(struct capture *c)
{
	return atomic_load_explicit(&c->write_pos, memory_order_acquire) -
		atomic_load_explicit(&c->read_pos, memory_order_relaxed);
}

struct capture_wait_args {
	struct capture *c;
	size_t want;
};

// Waits (without the GVL) until +want+ frames have arrived, the input
// closes or stops, or Ruby interrupts the thread.
static void *wait_for_frames(void *arg)
{
	struct capture_wait_args *a = arg;
	struct capture *c = a->c;

	pthread_mutex_lock(&c->lock);
	while (!c->interrupted && atomic_load(&c->open) && !atomic_load(&c->stopped)) {
		if (captured_frames(c) >= a->want) {
			break;
		}

		struct timespec ts;
		clock_gettime(CLOCK_REALTIME, &ts);
		ts.tv_nsec += WAIT_TIMEOUT_NS;
		if (ts.tv_nsec >= 1000000000) {
			ts.tv_sec++;
			ts.tv_nsec -= 1000000000;
		}
		pthread_cond_timedwait(&c->ready, &c->lock, &ts);
	}
	pthread_mutex_unlock(&c->lock);

	return NULL;
}

static void unblock_capture_wait(void *arg)
{
	capture_wake_reader(arg);
}

// Takes up to +max+ device frames from the ring (waiting for at least one
// period's worth, or +max+ if smaller), skipping the oldest frames beyond the
// queue limit.  Returns the number of frames copied into c->in_buf.
static size_t take_frames(struct capture *c, size_t max)
{
	size_t period = c->info.period;
	size_t want = max < period ? max : period;
	if (want < 1) {
		want = 1;
	}

	while (captured_frames(c) < want) {
		struct capture_wait_args args = { c, want };
		c->interrupted = 0;
		rb_thread_call_without_gvl(wait_for_frames, &args, unblock_capture_wait, c);
		rb_thread_check_ints();
		capture_check_open(c);
	}

	size_t rp = atomic_load_explicit(&c->read_pos, memory_order_relaxed);
	size_t available = captured_frames(c);

	// Keep live input near real time: skip what's beyond the queue limit
	if (available > c->queue_limit) {
		size_t skip = available - c->queue_limit;
		rp += skip;
		available -= skip;
		c->skipped += skip;
	}

	size_t n = available < max ? available : max;
	size_t ch = c->channels;
	size_t mask = c->capacity - 1;
	grow_buffer(&c->in_buf, &c->in_cap, n, ch);

	size_t start = rp & mask;
	size_t first = c->capacity - start;
	if (first > n) {
		first = n;
	}
	memcpy(c->in_buf, c->data + start * ch, first * ch * sizeof(float));
	memcpy(c->in_buf + first * ch, c->data, (n - first) * ch * sizeof(float));

	atomic_store_explicit(&c->read_pos, rp + n, memory_order_release);

	return n;
}

/*
 * call-seq:
 *   capture.read(frames) -> [channel_sfloat, ...]
 *
 * Returns +frames+ frames of captured audio at #sample_rate, one
 * Numo::SFloat per channel, waiting without the GVL until enough has
 * arrived.  Raises IOError if the input is closed, or FastAudio::Error if
 * the device stopped.
 */
static VALUE capture_read(VALUE self, VALUE frames_value)
{
	struct capture *c = get_capture(self);
	capture_check_open(c);

	size_t frames = NUM2SIZET(frames_value);
	size_t ch = c->channels;

	while (c->pending_count < frames) {
		size_t need = frames - c->pending_count;

		if (c->src == NULL) {
			size_t n = take_frames(c, need);
			grow_buffer(&c->pending, &c->pending_cap, c->pending_count + n, ch);
			memcpy(c->pending + c->pending_count * ch, c->in_buf, n * ch * sizeof(float));
			c->pending_count += n;
			continue;
		}

		// Device frames needed for +need+ output frames (plus a little for
		// the converter's delay)
		size_t in_need = (size_t)ceil(need / c->src_ratio) + 1;
		size_t n = take_frames(c, in_need);

		size_t out_cap = c->pending_count + (size_t)ceil(n * c->src_ratio) + 64;
		grow_buffer(&c->pending, &c->pending_cap, out_cap, ch);

		size_t used = 0;
		while (used < n) {
			SRC_DATA data = {
				.data_in = c->in_buf + used * ch,
				.input_frames = n - used,
				.data_out = c->pending + c->pending_count * ch,
				.output_frames = c->pending_cap - c->pending_count,
				.src_ratio = c->src_ratio,
				.end_of_input = 0,
			};

			int error = src_process(c->src, &data);
			if (error) {
				rb_raise(cError, "Resampling failed: %s", src_strerror(error));
			}

			used += data.input_frames_used;
			c->pending_count += data.output_frames_gen;

			if (data.input_frames_used == 0) {
				if (c->pending_cap - c->pending_count == 0) {
					grow_buffer(&c->pending, &c->pending_cap, c->pending_cap * 2, ch);
				} else {
					break; // libsamplerate keeps the rest internally
				}
			}
		}
	}

	// Deinterleave the first +frames+ pending frames into new SFloats
	VALUE result = rb_ary_new_capa(ch);
	for (size_t k = 0; k < ch; k++) {
		VALUE v = rb_funcall(numo_cSFloat, rb_intern("zeros"), 1, SIZET2NUM(frames));
		float *dst = (float *)(nary_get_pointer_for_write(v) + nary_get_offset(v));
		for (size_t i = 0; i < frames; i++) {
			dst[i] = c->pending[i * ch + k];
		}
		rb_ary_push(result, v);
	}

	c->pending_count -= frames;
	memmove(c->pending, c->pending + frames * ch, c->pending_count * ch * sizeof(float));

	return result;
}

/*
 * call-seq:
 *   capture.close -> nil
 *
 * Stops and closes the device.  A reader waiting in another thread raises
 * IOError.  Safe to call more than once.
 */
static VALUE capture_close(VALUE self)
{
	struct capture *c = get_capture(self);

	if (atomic_exchange(&c->open, 0) || c->device_ready || c->context_ready || c->info.ready) {
		capture_release_device(c);

		if (c->pid == getpid()) {
			capture_wake_reader(c);
		}
	}

	return Qnil;
}

static VALUE capture_closed(VALUE self)
{
	return atomic_load(&get_capture(self)->open) ? Qfalse : Qtrue;
}

/*
 * call-seq:
 *   capture.stopped? -> true or false
 *
 * True if the device stopped by itself (see Playback#stopped?): #read
 * raises FastAudio::Error.
 */
static VALUE capture_stopped(VALUE self)
{
	return atomic_load(&get_capture(self)->stopped) ? Qtrue : Qfalse;
}

static struct dev_info *open_capture_device(VALUE self)
{
	struct capture *c = get_capture(self);
	if (!c->info.ready) {
		rb_raise(rb_eIOError, "This input is closed");
	}
	return &c->info;
}

/* The sample rate #read returns. */
static VALUE capture_sample_rate(VALUE self)
{
	open_capture_device(self);
	return UINT2NUM(get_capture(self)->output_rate);
}

/* The sample rate the device captures at. */
static VALUE capture_device_rate(VALUE self)
{
	return UINT2NUM(open_capture_device(self)->rate);
}

/* True if #read resamples from the device's rate. */
static VALUE capture_resampling(VALUE self)
{
	return get_capture(self)->src ? Qtrue : Qfalse;
}

/* The device's period (callback size) in frames. */
static VALUE capture_period(VALUE self)
{
	return UINT2NUM(open_capture_device(self)->period);
}

/* The number of periods in the device's own buffer. */
static VALUE capture_periods(VALUE self)
{
	return UINT2NUM(open_capture_device(self)->periods);
}

/* The name of the device. */
static VALUE capture_device_name(VALUE self)
{
	return rb_utf8_str_new_cstr(open_capture_device(self)->name);
}

/* The backend in use, as a Symbol. */
static VALUE capture_backend(VALUE self)
{
	return open_capture_device(self)->backend;
}

/* The JACK port names (client:port), or nil for a miniaudio device. */
static VALUE capture_jack_ports(VALUE self)
{
	struct capture *c = get_capture(self);
	return c->jack && c->info.ready ? jack_port_names(&c->unit) : Qnil;
}

/* The number of channels. */
static VALUE capture_channels(VALUE self)
{
	return INT2NUM(get_capture(self)->channels);
}

/* The most device frames kept waiting for #read. */
static VALUE capture_queue_limit(VALUE self)
{
	return SIZET2NUM(get_capture(self)->queue_limit);
}

/*
 * call-seq:
 *   capture.stats -> { queued:, pending:, frames_captured:, overruns:, skipped:, repeated: }
 *
 * :queued device frames are waiting for #read (plus resampled frames
 * pending); :frames_captured counts every frame the device captured (its
 * clock); :overruns counts callbacks that found the ring full (audio
 * lost); :skipped counts frames #read skipped to stay near real time;
 * :repeated counts JACK cycles an asynchronous server ran twice for this
 * client (#repeated), captured once.
 */
static VALUE capture_stats(VALUE self)
{
	struct capture *c = get_capture(self);

	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("queued")), SIZET2NUM(captured_frames(c)));
	rb_hash_aset(h, ID2SYM(rb_intern("pending")), SIZET2NUM(c->pending_count));
	rb_hash_aset(h, ID2SYM(rb_intern("frames_captured")), SIZET2NUM(atomic_load(&c->frames_captured)));
	rb_hash_aset(h, ID2SYM(rb_intern("overruns")), SIZET2NUM(atomic_load(&c->overruns)));
	rb_hash_aset(h, ID2SYM(rb_intern("skipped")), SIZET2NUM(c->skipped));
	rb_hash_aset(h, ID2SYM(rb_intern("repeated")), SIZET2NUM(atomic_load(&c->jack_repeated)));

	return h;
}

/*
 * The JACK cycles an asynchronous server ran twice for this input, captured
 * once (stats[:repeated], without allocating a Hash; DeviceInput checks it
 * on every read).
 */
static VALUE capture_repeated(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_capture(self)->jack_repeated));
}

/* JACK MIDI ---------------------------------------------------------------- */

// MIDI ports on the shared JACK client.  Each direction has a lock-free byte
// ring of records: a 4-byte JACK frame time (input) or nothing (output), a
// 2-byte length, then the message bytes.  The process thread is the
// producer for input and the consumer for output.
#define MIDI_HEADER 6
#define MIDI_MAX_MESSAGE 65535

// For output messages that wrap around the ring (JACK's thread only)
static uint8_t midi_scratch[MIDI_MAX_MESSAGE];

struct jack_midi {
	struct mb_jack_unit unit;
	int output;

	uint8_t *data;
	size_t capacity; // bytes, a power of two
	_Atomic size_t write_pos;
	_Atomic size_t read_pos;
	_Atomic size_t messages; // messages that went through
	_Atomic size_t dropped; // messages that didn't fit (queue or port buffer)
	_Atomic size_t repeated; // messages of a repeated cycle, not queued again
	_Atomic size_t timing; // input: timing messages dropped (see #timing=)
	_Atomic int drop_timing; // input: drop timing messages (mb_midi_timing_message; #timing=)
	_Atomic size_t too_large; // output messages larger than the port buffer holds
	_Atomic size_t max_message; // output: the port buffer's room for one event, last cycle
	_Atomic size_t message_cap; // output, #cap_message (specs): a smaller room than the port's, 0 for none

	// Output only: timed short messages (see mb_midi_timed.h), and the
	// last cycle's frame time (JACK's thread; see midi_out_process)
	struct mb_midi_timed *timed;
	uint32_t out_frame;
	int out_cycled;

	// Output only: the playback whose ring frames #write_after's records
	// name (its JACK unit; read on JACK's thread only while that unit is
	// in the cycle's unit list, see midi_ring_frame), and its serial (the
	// writer's, to notice a new playback)
	_Atomic(struct mb_jack_unit *) follow;
	uint32_t follow_serial;

	// The last input cycle that had messages (JACK's thread only; see
	// midi_in_process)
	uint32_t last_frame;
	uint64_t last_print;
	int have_last;

	// #stall (specs): sleep stall_us in every stall_every-th callback
	_Atomic unsigned stall_us;
	_Atomic unsigned stall_every;
	unsigned stall_count; // JACK's thread only

	_Atomic int open;
	_Atomic int stopped;
	pid_t pid;

	pthread_mutex_t lock;
	pthread_cond_t ready;
	int interrupted;

	// Input only, once #wake_fd is asked (midi-wait-c-1): a pipe whose
	// read end becomes readable when messages are queued, written by a
	// helper thread that waits on +ready+ (the process callback never
	// writes to a file descriptor), so a reader can wait on it.
	int wake[2];
	_Atomic int wake_pending;
	_Atomic unsigned arrivals; // (the process callback: one more per cycle with messages)
	pthread_t waker;
	int waker_running;
	int waker_stop;
};

static void ring_put(struct jack_midi *m, size_t pos, const uint8_t *src, size_t n)
{
	size_t mask = m->capacity - 1;
	size_t start = pos & mask;
	size_t first = m->capacity - start < n ? m->capacity - start : n;
	memcpy(m->data + start, src, first);
	memcpy(m->data, src + first, n - first);
}

static void ring_get(struct jack_midi *m, size_t pos, uint8_t *dst, size_t n)
{
	size_t mask = m->capacity - 1;
	size_t start = pos & mask;
	size_t first = m->capacity - start < n ? m->capacity - start : n;
	memcpy(dst, m->data + start, first);
	memcpy(dst + first, m->data, n - first);
}

// FNV-1a over an input buffer's events (times, sizes, and bytes)
static uint64_t midi_fingerprint(void *buffer, uint32_t count)
{
	uint64_t h = 0xcbf29ce484222325ULL;
	for (uint32_t i = 0; i < count; i++) {
		uint32_t time;
		const uint8_t *bytes;
		size_t size;
		if (mb_jack_midi_get(buffer, i, &time, &bytes, &size) != 0) {
			continue;
		}
		uint8_t head[8] = {
			time & 0xff, (time >> 8) & 0xff, (time >> 16) & 0xff, time >> 24,
			size & 0xff, (size >> 8) & 0xff, (size >> 16) & 0xff, (size >> 24) & 0xff,
		};
		for (size_t k = 0; k < sizeof(head); k++) {
			h = (h ^ head[k]) * 0x100000001b3ULL;
		}
		for (size_t k = 0; k < size; k++) {
			h = (h ^ bytes[k]) * 0x100000001b3ULL;
		}
	}
	return h;
}

// JACK's thread: input port events into the ring
//
// An asynchronous JACK server (jackd without --sync) starts each cycle on
// time even when a client hasn't finished the last one, so a late client
// can be called twice in one server cycle.  Its port buffers (and the
// frame time) then belong to the server's current cycle both times, so the
// second call would queue the same messages again (a note-on twice, at the
// same frame).  A cycle with the frame time and the messages of the last
// one is that repeat and is skipped (counted in #stats).  Frame times
// always move between real cycles, so nothing else changes.  (A late
// client also misses cycles; their messages are gone, overwritten by the
// sending client's next cycle, and nothing here can bring them back.)
static void midi_in_process(struct mb_jack_unit *unit, uint32_t nframes)
{
	struct jack_midi *m = unit->user;

	unsigned stall_us = atomic_load_explicit(&m->stall_us, memory_order_relaxed);
	if (stall_us != 0 && ++m->stall_count % atomic_load_explicit(&m->stall_every, memory_order_relaxed) == 0) {
		struct timespec ts = { stall_us / 1000000, (stall_us % 1000000) * 1000L };
		nanosleep(&ts, NULL);
	}

	void *buffer = mb_jack_port_buffer(unit->ports[0], nframes);
	uint32_t count = mb_jack_midi_count(buffer);
	if (count == 0) {
		return;
	}

	uint32_t base = mb_jack_last_frame_time();
	uint64_t print = midi_fingerprint(buffer, count);
	if (m->have_last && base == m->last_frame && print == m->last_print) {
		atomic_fetch_add_explicit(&m->repeated, count, memory_order_relaxed);
		return;
	}
	m->last_frame = base;
	m->last_print = print;
	m->have_last = 1;

	size_t wp = atomic_load_explicit(&m->write_pos, memory_order_relaxed);
	size_t rp = atomic_load_explicit(&m->read_pos, memory_order_acquire);
	size_t start = wp;
	int drop_timing = atomic_load_explicit(&m->drop_timing, memory_order_relaxed);
	size_t timing = 0;

	for (uint32_t i = 0; i < count; i++) {
		uint32_t time;
		const uint8_t *bytes;
		size_t size;
		if (mb_jack_midi_get(buffer, i, &time, &bytes, &size) != 0 || size == 0) {
			continue;
		}
		if (drop_timing && mb_midi_timing_message(bytes, size)) {
			timing++;
			continue;
		}
		if (size > MIDI_MAX_MESSAGE || m->capacity - (wp - rp) < MIDI_HEADER + size) {
			atomic_fetch_add_explicit(&m->dropped, 1, memory_order_relaxed);
			continue;
		}

		uint8_t header[MIDI_HEADER];
		uint32_t frame = base + time;
		memcpy(header, &frame, 4);
		header[4] = size & 0xff;
		header[5] = size >> 8;
		ring_put(m, wp, header, MIDI_HEADER);
		ring_put(m, wp + MIDI_HEADER, bytes, size);
		wp += MIDI_HEADER + size;
		atomic_fetch_add_explicit(&m->messages, 1, memory_order_relaxed);
	}

	if (timing != 0) {
		atomic_fetch_add_explicit(&m->timing, timing, memory_order_relaxed);
	}
	if (wp == start) {
		return; // (only timing messages, or nothing fit: no reader to wake)
	}

	atomic_store_explicit(&m->write_pos, wp, memory_order_release);
	atomic_fetch_add_explicit(&m->arrivals, 1, memory_order_release);

	if (pthread_mutex_trylock(&m->lock) == 0) {
		pthread_cond_broadcast(&m->ready); // (a blocking #read and the wake helper)
		pthread_mutex_unlock(&m->lock);
	}
}

// JACK's thread: the JACK frame time a timed record's ring frame leaves on
// (mb_midi_timed_convert_fn), from the ring of the playback the output
// follows.  Playbacks run before MIDI outputs in each cycle
// (mb_jack_unit.early), so this cycle's pull is done, and a frame it took
// left where it went in the port buffer (after a concealment landing, or
// in a later chunk of a long period, as recorded).  A record with a zero
// or positive offset waits for that pull, so it is exact whatever happens
// before it: a cycle running short (the first audio not written yet, or
// an underrun; midi-out-first-note-2: notes queued with a JACK frame
// before the first audio was written sounded a period early whenever the
// first write came after the next cycle), a concealment landing, or a
// cycle the server skipped.  A negative offset must leave before its
// frame is pulled: once the frame is queued it leaves at the next cycle's
// start plus its distance from the read position (the frames before it
// are queued too, so no cycle can run short before it; not while
// concealment is active, since a landing can hold queued frames back, nor
// while the playback waits for its start: see playback_primed).  A
// record whose playback closed, or that names another one, leaves now.
static int midi_ring_frame(void *ctx, const struct mb_midi_timed_record *r, uint32_t now, uint32_t nframes, uint32_t *frame)
{
	struct jack_midi *m = ctx;
	struct mb_jack_unit *unit = atomic_load_explicit(&m->follow, memory_order_acquire);
	struct playback *p = unit != NULL && mb_jack_unit_running(unit) ? unit->user : NULL;
	if (p == NULL || p->serial != r->source || !p->jack_cycled) {
		*frame = now;
		return -1;
	}

	uint32_t f = r->frame;
	int ran = p->cycle_frame == now;
	if (ran) {
		for (int i = 0; i < p->cycle_runs; i++) {
			uint32_t k = f - (uint32_t)p->run_pos[i];
			if (k < p->run_count[i]) {
				*frame = now + p->run_offset[i] + k;
				return 1;
			}
		}
	}

	size_t rp = atomic_load_explicit(&p->read_pos, memory_order_relaxed);
	int32_t ahead = (int32_t)(f - (uint32_t)rp);
	if (ahead < 0) {
		// Played already (late): where it went if the ring kept up
		*frame = now + (uint32_t)(int32_t)(f - (uint32_t)(ran ? p->cycle_read_pos : rp));
		return 1;
	}

	size_t wp = atomic_load_explicit(&p->write_pos, memory_order_acquire);
	if (r->offset >= 0 || (int32_t)(f - (uint32_t)wp) >= 0 || p->cycle_holding) {
		return 0;
	}
	*frame = (ran ? now + nframes : now) + (uint32_t)ahead;
	return 1;
}

// JACK's thread: queued messages out of the ring into the output port (all
// at the start of the cycle; what doesn't fit waits for the next cycle),
// then the timed messages due in this cycle at their frames (see
// mb_midi_timed.h).  A message larger than this cycle's room for one event
// (the empty port buffer's; it can shrink after the message was queued,
// e.g. when the period changes) is dropped and counted
// (stats[:too_large]) rather than blocking the queue behind it.  A cycle an
// asynchronous server runs twice (the same frame time) leaves the port
// buffer as the first call wrote it (as playback_jack_process does), so
// nothing sent in it is lost or sent twice.
static void midi_out_process(struct mb_jack_unit *unit, uint32_t nframes)
{
	struct jack_midi *m = unit->user;
	uint32_t now = mb_jack_last_frame_time();
	if (m->out_cycled && now == m->out_frame) {
		atomic_fetch_add_explicit(&m->repeated, 1, memory_order_relaxed);
		return;
	}
	m->out_cycled = 1;
	m->out_frame = now;

	void *buffer = mb_jack_port_buffer(unit->ports[0], nframes);
	mb_jack_midi_clear(buffer);
	size_t room = mb_jack_midi_max_event_size(buffer);
	atomic_store_explicit(&m->max_message, room, memory_order_relaxed);
	size_t cap = atomic_load_explicit(&m->message_cap, memory_order_relaxed);
	if (cap != 0 && cap < room) {
		room = cap;
	}

	size_t rp = atomic_load_explicit(&m->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&m->write_pos, memory_order_acquire);

	while (wp - rp >= MIDI_HEADER) {
		uint8_t header[MIDI_HEADER];
		ring_get(m, rp, header, MIDI_HEADER);
		size_t size = header[4] | (header[5] << 8);

		// Straight from the ring, or copied if it wraps around the end
		size_t start = (rp + MIDI_HEADER) & (m->capacity - 1);
		const uint8_t *bytes = m->data + start;
		if (start + size > m->capacity) {
			ring_get(m, rp + MIDI_HEADER, midi_scratch, size);
			bytes = midi_scratch;
		}

		if (size > room) {
			// Too large for this cycle's room, which may have shrunk since
			// it was queued: drop it rather than block the queue
			atomic_fetch_add_explicit(&m->too_large, 1, memory_order_relaxed);
			rp += MIDI_HEADER + size;
			continue;
		}

		if (mb_jack_midi_write(buffer, 0, bytes, size) != 0) {
			if (mb_jack_midi_count(buffer) == 0) {
				// Too large for any cycle: drop it rather than block the queue
				atomic_fetch_add_explicit(&m->too_large, 1, memory_order_relaxed);
				rp += MIDI_HEADER + size;
				continue;
			}
			break; // the port buffer is full; try again next cycle
		}
		rp += MIDI_HEADER + size;
		atomic_fetch_add_explicit(&m->messages, 1, memory_order_relaxed);
	}

	atomic_store_explicit(&m->read_pos, rp, memory_order_release);

	if (m->timed != NULL) {
		mb_midi_timed_stage(m->timed, now);
		mb_midi_timed_convert(m->timed, now, nframes, midi_ring_frame, m);
		mb_midi_timed_emit(m->timed, buffer, now, nframes, mb_jack_midi_write);
	}
}

static void midi_jack_shutdown(struct mb_jack_unit *unit)
{
	struct jack_midi *m = unit->user;
	atomic_store(&m->stopped, 1);
	if (pthread_mutex_trylock(&m->lock) == 0) {
		pthread_cond_broadcast(&m->ready);
		pthread_mutex_unlock(&m->lock);
	}
}

// Stops the wake helper and closes its pipe (see #wake_fd).
static void jack_midi_wake_stop(struct jack_midi *m)
{
	if (m->pid != getpid()) {
		return;
	}
	if (m->waker_running) {
		pthread_mutex_lock(&m->lock);
		m->waker_stop = 1;
		pthread_cond_broadcast(&m->ready);
		pthread_mutex_unlock(&m->lock);
		pthread_join(m->waker, NULL);
		m->waker_running = 0;
	}
	for (int i = 0; i < 2; i++) {
		if (m->wake[i] >= 0) {
			close(m->wake[i]);
		}
		m->wake[i] = -1;
	}
}

static void jack_midi_release(struct jack_midi *m)
{
	atomic_store(&m->open, 0);
	if (m->pid == getpid()) {
		mb_jack_detach(&m->unit);
	}
	jack_midi_wake_stop(m);
}

static void jack_midi_free(void *ptr)
{
	struct jack_midi *m = ptr;
	jack_midi_release(m);
	free(m->data);
	free(m->timed);
	if (m->pid == getpid()) {
		pthread_cond_destroy(&m->ready);
		pthread_mutex_destroy(&m->lock);
	}
	free(m);
}

static size_t jack_midi_memsize(const void *ptr)
{
	const struct jack_midi *m = ptr;
	return sizeof(*m) + m->capacity + (m->timed ? sizeof(*m->timed) : 0);
}

static const rb_data_type_t jack_midi_type = {
	.wrap_struct_name = "MB::Sound::FastAudio::JackMIDI",
	.function = {
		.dmark = NULL,
		.dfree = jack_midi_free,
		.dsize = jack_midi_memsize,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static VALUE jack_midi_alloc(VALUE klass)
{
	struct jack_midi *m = calloc(1, sizeof(struct jack_midi));
	if (m == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate JACK MIDI");
	}
	m->pid = getpid();
	m->wake[0] = m->wake[1] = -1;
	pthread_mutex_init(&m->lock, NULL);
	pthread_cond_init(&m->ready, NULL);
	return TypedData_Wrap_Struct(klass, &jack_midi_type, m);
}

static struct jack_midi *get_jack_midi(VALUE self)
{
	struct jack_midi *m;
	TypedData_Get_Struct(self, struct jack_midi, &jack_midi_type, m);
	if (m->data == NULL) {
		rb_raise(cError, "JACK MIDI was not initialized");
	}
	return m;
}

static void jack_midi_check_open(struct jack_midi *m)
{
	if (m->pid != getpid()) {
		rb_raise(rb_eIOError, "This MIDI port was opened by another process (pid %d)", (int)m->pid);
	}
	if (!atomic_load(&m->open)) {
		rb_raise(rb_eIOError, "This MIDI port is closed");
	}
	if (atomic_load(&m->stopped)) {
		rb_raise(cError, "The JACK server closed the connection");
	}
}

struct jack_midi_open_args {
	struct jack_midi *m;
	const char *client_name;
	VALUE name;
};

static VALUE jack_midi_open_body(VALUE arg)
{
	struct jack_midi_open_args *a = (struct jack_midi_open_args *)arg;
	VALUE names = rb_ary_new_from_args(1, a->name);
	jack_register_ports(&a->m->unit, a->client_name, names, 1, a->m->output);
	atomic_store(&a->m->open, 1);
	mb_jack_attach(&a->m->unit);
	return Qnil;
}

static VALUE jack_midi_open_rescue(VALUE arg, VALUE exception)
{
	jack_midi_release(((struct jack_midi_open_args *)arg)->m);
	rb_exc_raise(exception);
	return Qnil;
}

// Shared by JackMIDIInput.new and JackMIDIOutput.new
static VALUE jack_midi_initialize(VALUE self, VALUE client_name, VALUE port_name, VALUE queue_bytes, int output)
{
	struct jack_midi *m;
	TypedData_Get_Struct(self, struct jack_midi, &jack_midi_type, m);
	if (m->data != NULL) {
		rb_raise(cError, "JACK MIDI is already initialized");
	}

	long bytes = NUM2LONG(queue_bytes);
	if (bytes < 1024 || bytes > (1L << 26)) {
		rb_raise(rb_eArgError, "Queue size must be 1024..%ld bytes (got %ld)", 1L << 26, bytes);
	}

	size_t capacity = 1024;
	while (capacity < (size_t)bytes) {
		capacity <<= 1;
	}
	m->data = calloc(capacity, 1);
	if (m->data == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate the MIDI queue");
	}
	m->capacity = capacity;
	m->output = output;
	if (output) {
		m->timed = calloc(1, sizeof(struct mb_midi_timed));
		if (m->timed == NULL) {
			rb_raise(rb_eNoMemError, "Could not allocate the timed MIDI queue");
		}
	}
	m->unit.process = output ? midi_out_process : midi_in_process;
	m->unit.shutdown = midi_jack_shutdown;
	m->unit.user = m;

	struct jack_midi_open_args args = { m, StringValueCStr(client_name), port_name };
	StringValueCStr(port_name);
	rb_rescue2(jack_midi_open_body, (VALUE)&args, jack_midi_open_rescue, (VALUE)&args, rb_eException, (VALUE)0);
	RB_GC_GUARD(client_name);
	RB_GC_GUARD(port_name);

	return self;
}

/*
 * call-seq:
 *   JackMIDIInput.new(client_name, port_name, queue_bytes)
 *
 * A MIDI input port named +port_name+ on the process's shared JACK client
 * (opened as +client_name+ on first use).  Up to +queue_bytes+ of messages
 * (plus 6 bytes each) wait for #read; more are dropped and counted.
 */
static VALUE jack_midi_in_initialize(VALUE self, VALUE client_name, VALUE port_name, VALUE queue_bytes)
{
	return jack_midi_initialize(self, client_name, port_name, queue_bytes, 0);
}

/*
 * call-seq:
 *   JackMIDIOutput.new(client_name, port_name, queue_bytes)
 *
 * A MIDI output port on the shared JACK client (see JackMIDIInput.new).
 * #write queues messages that the next JACK cycle sends.
 */
static VALUE jack_midi_out_initialize(VALUE self, VALUE client_name, VALUE port_name, VALUE queue_bytes)
{
	return jack_midi_initialize(self, client_name, port_name, queue_bytes, 1);
}

static size_t midi_queued(struct jack_midi *m)
{
	return atomic_load_explicit(&m->write_pos, memory_order_acquire) -
		atomic_load_explicit(&m->read_pos, memory_order_relaxed);
}

static void *wait_for_midi(void *arg)
{
	struct jack_midi *m = arg;

	pthread_mutex_lock(&m->lock);
	while (!m->interrupted && atomic_load(&m->open) && !atomic_load(&m->stopped) && midi_queued(m) == 0) {
		struct timespec ts;
		clock_gettime(CLOCK_REALTIME, &ts);
		ts.tv_nsec += WAIT_TIMEOUT_NS;
		if (ts.tv_nsec >= 1000000000) {
			ts.tv_sec++;
			ts.tv_nsec -= 1000000000;
		}
		pthread_cond_timedwait(&m->ready, &m->lock, &ts);
	}
	pthread_mutex_unlock(&m->lock);

	return NULL;
}

static void unblock_midi_wait(void *arg)
{
	struct jack_midi *m = arg;
	pthread_mutex_lock(&m->lock);
	m->interrupted = 1;
	pthread_cond_broadcast(&m->ready);
	pthread_mutex_unlock(&m->lock);
}

/*
 * call-seq:
 *   input.read(blocking) -> [[frame_time, bytes], ...]
 *
 * The messages received since the last read, each with the JACK frame time
 * (the server's frame counter, wrapping at 2**32) of its sample in the
 * cycle it arrived in, and its bytes as a binary String.  With +blocking+,
 * waits (without the GVL) for at least one message.
 */
// The wake helper's thread (see #wake_fd): a byte into the pipe whenever
// messages are queued and the reader has not been woken for them yet.
static void *jack_midi_waker(void *arg)
{
	struct jack_midi *m = arg;
	pthread_mutex_lock(&m->lock);
	while (!m->waker_stop) {
		unsigned seen = atomic_load_explicit(&m->arrivals, memory_order_acquire);
		if (midi_queued(m) > 0 && atomic_exchange(&m->wake_pending, 1) == 0) {
			char b = 1;
			ssize_t r = write(m->wake[1], &b, 1);
			(void)r;
		}
		// (the process callback broadcasts when messages arrive, but its
		// trylock skips the broadcast while this thread holds the lock:
		// messages that came meanwhile are seen here, and the timeout covers
		// the last instructions before the wait)
		struct timespec ts;
		clock_gettime(CLOCK_REALTIME, &ts);
		ts.tv_nsec += 10000000;
		if (ts.tv_nsec >= 1000000000) {
			ts.tv_sec++;
			ts.tv_nsec -= 1000000000;
		}
		if (atomic_load_explicit(&m->arrivals, memory_order_acquire) != seen) {
			continue;
		}
		pthread_cond_timedwait(&m->ready, &m->lock, &ts);
	}
	pthread_mutex_unlock(&m->lock);
	return NULL;
}

// Empties the wake pipe and clears its flag (before reading the ring).
static void jack_midi_wake_drain(struct jack_midi *m)
{
	if (m->wake[0] < 0) {
		return;
	}
	char junk[64];
	while (read(m->wake[0], junk, sizeof(junk)) > 0) {
	}
	atomic_store(&m->wake_pending, 0);
}

/*
 * call-seq:
 *   input.wake_fd -> Integer
 *
 * The read end of a pipe that becomes readable when messages are queued
 * (#read and #read_into empty it), for a reader that waits (IO.select,
 * IO#wait_readable) instead of polling.  The first call starts a helper
 * thread that turns the process callback's signal into the pipe's byte
 * (the callback itself never writes to a file descriptor).  Closed with
 * the input.
 */
static VALUE jack_midi_wake_fd(VALUE self)
{
	struct jack_midi *m = get_jack_midi(self);
	jack_midi_check_open(m);
	if (m->output) {
		rb_raise(rb_eIOError, "This is a MIDI output");
	}
	if (m->wake[0] < 0) {
		if (pipe(m->wake) != 0) {
			m->wake[0] = m->wake[1] = -1;
			rb_sys_fail("Creating the JACK MIDI input's wake pipe");
		}
		for (int i = 0; i < 2; i++) {
			fcntl(m->wake[i], F_SETFL, fcntl(m->wake[i], F_GETFL) | O_NONBLOCK);
			fcntl(m->wake[i], F_SETFD, FD_CLOEXEC);
		}
		m->waker_stop = 0;
		atomic_store(&m->wake_pending, 0);
		if (pthread_create(&m->waker, NULL, jack_midi_waker, m) != 0) {
			close(m->wake[0]);
			close(m->wake[1]);
			m->wake[0] = m->wake[1] = -1;
			rb_raise(cError, "Could not start the JACK MIDI input's wake helper");
		}
		m->waker_running = 1;
	}
	return INT2NUM(m->wake[0]);
}

static VALUE jack_midi_read(VALUE self, VALUE blocking)
{
	struct jack_midi *m = get_jack_midi(self);
	jack_midi_check_open(m);
	if (m->output) {
		rb_raise(rb_eIOError, "This is a MIDI output");
	}

	jack_midi_wake_drain(m);
	while (RTEST(blocking) && midi_queued(m) == 0) {
		m->interrupted = 0;
		rb_thread_call_without_gvl(wait_for_midi, m, unblock_midi_wait, m);
		rb_thread_check_ints();
		jack_midi_check_open(m);
	}

	size_t rp = atomic_load_explicit(&m->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&m->write_pos, memory_order_acquire);
	if (wp - rp < MIDI_HEADER) {
		return jack_midi_empty_read; // (nothing: the shared frozen result, no allocation)
	}

	VALUE result = rb_ary_new();
	while (wp - rp >= MIDI_HEADER) {
		uint8_t header[MIDI_HEADER];
		ring_get(m, rp, header, MIDI_HEADER);
		uint32_t frame;
		memcpy(&frame, header, 4);
		size_t size = header[4] | (header[5] << 8);

		VALUE bytes = rb_str_buf_new(size);
		ring_get(m, rp + MIDI_HEADER, (uint8_t *)RSTRING_PTR(bytes), size);
		rb_str_set_len(bytes, size);
		rb_enc_associate(bytes, rb_ascii8bit_encoding());

		rb_ary_push(result, rb_ary_new_from_args(2, UINT2NUM(frame), bytes));
		rp += MIDI_HEADER + size;
	}

	atomic_store_explicit(&m->read_pos, rp, memory_order_release);
	return result;
}

/*
 * call-seq:
 *   input.read_into(list) -> count
 *
 * Like #read (without waiting), into +list+ (an Array the caller keeps):
 * list[0, count] are the messages, [frame_time, bytes] each, reusing the
 * pairs and Strings +list+ already holds (see mb_midi_read.h); entries
 * past +count+ are left from earlier reads.  Allocates nothing per message
 * once +list+ is as long as a read's messages.  Copy a String to keep it.
 */
static VALUE jack_midi_read_into(VALUE self, VALUE list)
{
	struct jack_midi *m = get_jack_midi(self);
	jack_midi_check_open(m);
	if (m->output) {
		rb_raise(rb_eIOError, "This is a MIDI output");
	}
	Check_Type(list, T_ARRAY);
	rb_check_frozen(list);
	jack_midi_wake_drain(m);

	size_t rp = atomic_load_explicit(&m->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&m->write_pos, memory_order_acquire);
	long count = 0;
	uint8_t msg[MIDI_MAX_MESSAGE];

	while (wp - rp >= MIDI_HEADER) {
		uint8_t header[MIDI_HEADER];
		ring_get(m, rp, header, MIDI_HEADER);
		uint32_t frame;
		memcpy(&frame, header, 4);
		size_t size = header[4] | (header[5] << 8);

		ring_get(m, rp + MIDI_HEADER, msg, size);
		mb_midi_list_store(list, count++, UINT2NUM(frame), msg, size);
		rp += MIDI_HEADER + size;
	}

	atomic_store_explicit(&m->read_pos, rp, memory_order_release);
	return LONG2NUM(count);
}

/*
 * call-seq:
 *   output.write(bytes) -> bytes.bytesize
 *
 * Queues one MIDI message (a binary String) for the next JACK cycle.
 * Raises FastAudio::Error if the queue is full.
 */
static VALUE jack_midi_write(VALUE self, VALUE bytes)
{
	struct jack_midi *m = get_jack_midi(self);
	jack_midi_check_open(m);
	if (!m->output) {
		rb_raise(rb_eIOError, "This is a MIDI input");
	}

	StringValue(bytes);
	size_t size = RSTRING_LEN(bytes);
	if (size == 0) {
		return INT2NUM(0);
	}
	if (size > MIDI_MAX_MESSAGE) {
		rb_raise(rb_eArgError, "MIDI messages are limited to %d bytes (got %zu)", MIDI_MAX_MESSAGE, size);
	}

	size_t room = atomic_load(&m->max_message);
	if (room != 0 && size > room) {
		atomic_fetch_add_explicit(&m->too_large, 1, memory_order_relaxed);
		rb_raise(rb_eArgError, "This JACK MIDI port takes messages of up to %zu bytes per cycle (got %zu)", room, size);
	}

	size_t wp = atomic_load_explicit(&m->write_pos, memory_order_relaxed);
	size_t rp = atomic_load_explicit(&m->read_pos, memory_order_acquire);
	if (m->capacity - (wp - rp) < MIDI_HEADER + size) {
		atomic_fetch_add_explicit(&m->dropped, 1, memory_order_relaxed);
		rb_raise(cError, "The JACK MIDI output queue is full");
	}

	uint8_t header[MIDI_HEADER] = { 0, 0, 0, 0, size & 0xff, size >> 8 };
	ring_put(m, wp, header, MIDI_HEADER);
	ring_put(m, wp + MIDI_HEADER, (const uint8_t *)RSTRING_PTR(bytes), size);
	atomic_store_explicit(&m->write_pos, wp + MIDI_HEADER + size, memory_order_release);

	RB_GC_GUARD(bytes);
	return SIZET2NUM(size);
}

/* Closes the port.  A reader waiting in another thread raises IOError. */
static VALUE jack_midi_close(VALUE self)
{
	struct jack_midi *m = get_jack_midi(self);
	if (atomic_load(&m->open)) {
		jack_midi_release(m);
		if (m->pid == getpid()) {
			unblock_midi_wait(m);
		}
	}
	return Qnil;
}

static VALUE jack_midi_closed(VALUE self)
{
	return atomic_load(&get_jack_midi(self)->open) ? Qfalse : Qtrue;
}

/* The port's full name (client:port), or nil once closed. */
static VALUE jack_midi_port_name(VALUE self)
{
	struct jack_midi *m = get_jack_midi(self);
	const char *name = atomic_load(&m->open) && m->unit.port_count ? mb_jack_port_name(m->unit.ports[0]) : NULL;
	return name != NULL ? rb_utf8_str_new_cstr(name) : Qnil;
}

/*
 * { messages:, dropped:, repeated:, queued: } (queued in bytes; repeated:
 * messages of a cycle the server ran twice, received once)
 */
static VALUE jack_midi_stats(VALUE self)
{
	struct jack_midi *m = get_jack_midi(self);
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("messages")), SIZET2NUM(atomic_load(&m->messages)));
	rb_hash_aset(h, ID2SYM(rb_intern("dropped")), SIZET2NUM(atomic_load(&m->dropped)));
	rb_hash_aset(h, ID2SYM(rb_intern("repeated")), SIZET2NUM(atomic_load(&m->repeated)));
	rb_hash_aset(h, ID2SYM(rb_intern("queued")), SIZET2NUM(midi_queued(m)));
	if (!m->output) {
		rb_hash_aset(h, ID2SYM(rb_intern("timing")), SIZET2NUM(atomic_load(&m->timing)));
	}
	if (m->output) {
		struct mb_midi_timed *t = m->timed;
		rb_hash_aset(h, ID2SYM(rb_intern("too_large")), SIZET2NUM(atomic_load(&m->too_large)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_sent")), SIZET2NUM(atomic_load(&t->sent)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_late")), SIZET2NUM(atomic_load(&t->late)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_max_late")), INT2NUM(atomic_load(&t->max_late)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_dropped")), SIZET2NUM(atomic_load(&t->dropped)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_pending")), SIZET2NUM(mb_midi_timed_pending(t)));
		rb_hash_aset(h, ID2SYM(rb_intern("timed_waiting")), SIZET2NUM(mb_midi_timed_waiting(t)));
	}
	return h;
}

static struct jack_midi *get_jack_midi_output(VALUE self)
{
	struct jack_midi *m = get_jack_midi(self);
	jack_midi_check_open(m);
	if (!m->output) {
		rb_raise(rb_eIOError, "This is a MIDI input");
	}
	return m;
}

/*
 * call-seq:
 *   output.write_at(frame, status, data1, data2) -> true or false
 *
 * Queues one short message (a channel message, or a one-byte realtime
 * message such as clock 0xF8; +data1+ and +data2+ are ignored past the
 * message's length) to leave on JACK frame time +frame+ (wrapping at 2**32,
 * as JackMIDIInput's times and Playback#jack_frame_of): in the cycle that
 * holds it, at its offset, or at the start of the next cycle if it is late.
 * Messages on one port leave sorted by frame whatever order they were
 * queued in (equal frames in queue order), after the cycle's #write
 * messages.  Allocates nothing; for the render thread.  False if the queue
 * was full (the message is dropped and counted in #stats).  SysEx and other
 * long messages go through #write.
 */
static VALUE jack_midi_write_at(VALUE self, VALUE frame, VALUE status, VALUE data1, VALUE data2)
{
	struct jack_midi *m = get_jack_midi_output(self);
	uint8_t bytes[3] = { NUM2UINT(status) & 0xff, NUM2UINT(data1) & 0x7f, NUM2UINT(data2) & 0x7f };
	int size = mb_midi_timed_size(bytes[0]);
	if (size == 0) {
		rb_raise(rb_eArgError, "write_at takes channel and one-byte system messages (status 0x%02x); use write for SysEx", bytes[0]);
	}
	return mb_midi_timed_put(m->timed, (uint32_t)NUM2ULL(frame), bytes, size) == 0 ? Qtrue : Qfalse;
}

// For FastAudio.timed_midi_probe: a pretend port buffer that takes +room+
// more messages, appending [frame, bytes] pairs to +out+.
struct timed_midi_probe_port {
	VALUE out;
	size_t room;
	uint32_t now;
};

static int timed_midi_probe_write(void *buffer, uint32_t offset, const uint8_t *bytes, size_t size)
{
	struct timed_midi_probe_port *p = buffer;
	if (p->room == 0) {
		return -1;
	}
	p->room--;
	rb_ary_push(p->out, rb_assoc_new(UINT2NUM(p->now + offset), rb_str_new((const char *)bytes, (long)size)));
	return 0;
}

static int timed_midi_probe_convert(void *ctx, const struct mb_midi_timed_record *r, uint32_t now, uint32_t nframes,
		uint32_t *frame)
{
	(void)ctx; (void)r; (void)now; (void)nframes; (void)frame;
	return 0; // (the probe queues no ring records)
}

/*
 * call-seq: MB::Sound::FastAudio.timed_midi_probe(operations) -> Hash
 *
 * For specs: runs a timed MIDI queue (mb_midi_timed.h, as a JackMIDIOutput's)
 * without JACK, so its producer and its cycles interleave exactly as given.
 * +operations+ is an Array of:
 *
 * - [:put, frame, status, data1, data2] (#write_at's queueing)
 * - [:group, frame, [[status, data1, data2], ...]] (#write_group_at's)
 * - [:cycle, now, nframes, room] (one process cycle starting at frame +now+
 *   whose port buffer takes +room+ more messages)
 * - [:discard] (#discard_timed)
 *
 * Returns { emitted: [[frame, bytes], ...], results: [true or false for
 * each put and group], sent:, late:, dropped:, pending: (records in the
 * ring), staged: }.
 */
static VALUE ruby_timed_midi_probe(VALUE self, VALUE operations)
{
	(void)self;
	Check_Type(operations, T_ARRAY);
	VALUE holder = rb_str_new(NULL, (long)sizeof(struct mb_midi_timed));
	struct mb_midi_timed *t = (struct mb_midi_timed *)RSTRING_PTR(holder);
	memset(t, 0, sizeof(*t));
	struct timed_midi_probe_port port = { .out = rb_ary_new(), .room = 0, .now = 0 };
	VALUE results = rb_ary_new();

	for (long i = 0; i < RARRAY_LEN(operations); i++) {
		VALUE op = rb_ary_entry(operations, i);
		Check_Type(op, T_ARRAY);
		ID kind = SYM2ID(rb_ary_entry(op, 0));
		if (kind == rb_intern("put")) {
			uint8_t bytes[3] = {
				NUM2UINT(rb_ary_entry(op, 2)) & 0xff, NUM2UINT(rb_ary_entry(op, 3)) & 0x7f, NUM2UINT(rb_ary_entry(op, 4)) & 0x7f
			};
			int size = mb_midi_timed_size(bytes[0]);
			rb_ary_push(results, mb_midi_timed_put(t, (uint32_t)NUM2ULL(rb_ary_entry(op, 1)), bytes, size) == 0 ? Qtrue : Qfalse);
		} else if (kind == rb_intern("group")) {
			VALUE msgs = rb_ary_entry(op, 2);
			Check_Type(msgs, T_ARRAY);
			long count = RARRAY_LEN(msgs);
			if (count > 16) {
				rb_raise(rb_eArgError, "groups are up to 16 messages");
			}
			uint8_t bytes[16][3];
			int sizes[16];
			for (long j = 0; j < count; j++) {
				VALUE m = rb_ary_entry(msgs, j);
				bytes[j][0] = NUM2UINT(rb_ary_entry(m, 0)) & 0xff;
				bytes[j][1] = NUM2UINT(rb_ary_entry(m, 1)) & 0x7f;
				bytes[j][2] = NUM2UINT(rb_ary_entry(m, 2)) & 0x7f;
				sizes[j] = mb_midi_timed_size(bytes[j][0]);
			}
			int r = mb_midi_timed_put_group(t, (uint32_t)NUM2ULL(rb_ary_entry(op, 1)), (const uint8_t (*)[3])bytes, sizes, (int)count);
			rb_ary_push(results, r == 0 ? Qtrue : Qfalse);
		} else if (kind == rb_intern("cycle")) {
			uint32_t now = (uint32_t)NUM2ULL(rb_ary_entry(op, 1));
			uint32_t nframes = NUM2UINT(rb_ary_entry(op, 2));
			port.room = NUM2SIZET(rb_ary_entry(op, 3));
			port.now = now;
			mb_midi_timed_stage(t, now);
			mb_midi_timed_convert(t, now, nframes, timed_midi_probe_convert, NULL);
			mb_midi_timed_emit(t, &port, now, nframes, timed_midi_probe_write);
		} else if (kind == rb_intern("discard")) {
			mb_midi_timed_discard(t);
		} else {
			rb_raise(rb_eArgError, "unknown probe operation %"PRIsVALUE, rb_ary_entry(op, 0));
		}
	}

	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("emitted")), port.out);
	rb_hash_aset(h, ID2SYM(rb_intern("results")), results);
	rb_hash_aset(h, ID2SYM(rb_intern("sent")), SIZET2NUM(atomic_load(&t->sent)));
	rb_hash_aset(h, ID2SYM(rb_intern("late")), SIZET2NUM(atomic_load(&t->late)));
	rb_hash_aset(h, ID2SYM(rb_intern("dropped")), SIZET2NUM(atomic_load(&t->dropped)));
	rb_hash_aset(h, ID2SYM(rb_intern("pending")), SIZET2NUM(mb_midi_timed_pending(t)));
	rb_hash_aset(h, ID2SYM(rb_intern("staged")), SIZET2NUM(t->stage_count));
	RB_GC_GUARD(holder);
	return h;
}

/*
 * call-seq:
 *   output.write_group_at(frame, messages) -> true or false
 *
 * Queues +messages+ (an Array of up to 16 short messages, each an Array of
 * a status byte and its data bytes, as #write_at takes them) as one group
 * on JACK frame time +frame+: they leave in this order with nothing between
 * them, in one cycle unless the port's buffer fills (then the rest first
 * in the next), and are queued all or none.  For a 14-bit NRPN's four
 * controllers (MIDI::Feedback).  Allocates nothing.  False if the queue
 * can't take them all (none is queued; all are counted in #stats).
 */
static VALUE jack_midi_write_group_at(VALUE self, VALUE frame, VALUE messages)
{
	struct jack_midi *m = get_jack_midi_output(self);
	Check_Type(messages, T_ARRAY);
	long count = RARRAY_LEN(messages);
	if (count > 16) {
		rb_raise(rb_eArgError, "write_group_at takes at most 16 messages (got %ld)", count);
	}
	uint8_t bytes[16][3];
	int sizes[16];
	for (long i = 0; i < count; i++) {
		VALUE msg = rb_ary_entry(messages, i);
		Check_Type(msg, T_ARRAY);
		long n = RARRAY_LEN(msg);
		if (n < 1) {
			rb_raise(rb_eArgError, "write_group_at's messages need a status byte");
		}
		bytes[i][0] = NUM2UINT(rb_ary_entry(msg, 0)) & 0xff;
		bytes[i][1] = n > 1 ? NUM2UINT(rb_ary_entry(msg, 1)) & 0x7f : 0;
		bytes[i][2] = n > 2 ? NUM2UINT(rb_ary_entry(msg, 2)) & 0x7f : 0;
		sizes[i] = mb_midi_timed_size(bytes[i][0]);
		if (sizes[i] == 0) {
			rb_raise(rb_eArgError, "write_group_at takes channel and one-byte system messages (status 0x%02x); use write for SysEx", bytes[i][0]);
		}
	}
	return mb_midi_timed_put_group(m->timed, (uint32_t)NUM2ULL(frame), (const uint8_t (*)[3])bytes, sizes, (int)count) == 0 ? Qtrue : Qfalse;
}

/*
 * call-seq:
 *   output.write_after(playback, ahead, offset, status, data1, data2) -> true, false, or nil
 *
 * Queues one short message (see #write_at) to leave +offset+ frames (at the
 * device's rate; negative for early) after the audio of the frame +ahead+
 * frames past +playback+'s write position (the next frame Playback#write
 * queues is 0) leaves for the ports.  JACK's thread places it from where
 * the ring's frames actually go: in the cycle that plays the frame (for a
 * negative offset, once the frame is queued), so it stays with its audio
 * at any start, through underruns and their concealment (until then it
 * waits; stats[:timed_waiting]).  The
 * port then follows +playback+ (its unit, checked each cycle): messages
 * still waiting for a playback the port no longer follows, or one that
 * closed, leave at once, counted late.  Allocates nothing; for the render
 * thread (the one writing +playback+).  False if the queue was full (the
 * message is dropped and counted); nil if +playback+ isn't on JACK (use
 * #write_at).
 */
static VALUE jack_midi_write_after(VALUE self, VALUE playback, VALUE ahead, VALUE offset, VALUE status, VALUE data1, VALUE data2)
{
	struct jack_midi *m = get_jack_midi_output(self);
	struct playback *p = get_playback(playback);
	uint8_t bytes[3] = { NUM2UINT(status) & 0xff, NUM2UINT(data1) & 0x7f, NUM2UINT(data2) & 0x7f };
	int size = mb_midi_timed_size(bytes[0]);
	if (size == 0) {
		rb_raise(rb_eArgError, "write_after takes channel and one-byte system messages (status 0x%02x); use write for SysEx", bytes[0]);
	}
	long long a = NUM2LL(ahead);
	int32_t o = NUM2INT(offset);
	if (!p->jack || !p->info.ready || !atomic_load(&p->open)) {
		return Qnil;
	}

	if (m->follow_serial != p->serial) {
		atomic_store_explicit(&m->follow, &p->unit, memory_order_release);
		m->follow_serial = p->serial;
	}
	size_t wp = atomic_load_explicit(&p->write_pos, memory_order_acquire);
	uint32_t f = (uint32_t)wp + (uint32_t)a;
	return mb_midi_timed_put_ring(m->timed, f, o, p->serial, bytes, size) == 0 ? Qtrue : Qfalse;
}

/*
 * Drops every timed message queued so far and not yet sent (at the next
 * cycle).  Messages queued afterwards, and #write's, are kept.
 */
static VALUE jack_midi_discard_timed(VALUE self)
{
	mb_midi_timed_discard(get_jack_midi_output(self)->timed);
	return Qnil;
}

/*
 * The largest message the port's buffer held in the last cycle (its room
 * for one event when empty), or 0 before the first cycle.  #write raises
 * for longer messages.
 */
static VALUE jack_midi_max_message(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_jack_midi(self)->max_message));
}

/*
 * call-seq:
 *   output.cap_message(bytes) -> nil
 *
 * For specs: limits the room for one message to +bytes+ (0 lifts the
 * limit) in JACK's thread only, as if the port buffer shrank after
 * messages were queued (a period change): queued messages larger than that
 * are dropped and counted (stats[:too_large]) when their turn comes.
 * #write and #max_message keep the port's own room.
 */
static VALUE jack_midi_cap_message(VALUE self, VALUE bytes)
{
	struct jack_midi *m = get_jack_midi_output(self);
	atomic_store(&m->message_cap, NUM2SIZET(bytes));
	return Qnil;
}

/*
 * The messages of repeated cycles received once (stats[:repeated], without
 * allocating a Hash; MIDI::Input checks it on every read).
 */
static VALUE jack_midi_repeated(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_jack_midi(self)->repeated));
}

/*
 * call-seq:
 *   input.stall(microseconds, every) -> nil
 *
 * For specs: makes every +every+-th JACK callback of this input sleep for
 * +microseconds+ before reading its port, like a client thread the system
 * didn't schedule in time (0 microseconds stops).  An asynchronous server
 * then skips and repeats cycles for the client (see midi_in_process).
 */
static VALUE jack_midi_stall(VALUE self, VALUE microseconds, VALUE every)
{
	struct jack_midi *m = get_jack_midi(self);
	unsigned us = NUM2UINT(microseconds);
	unsigned n = NUM2UINT(every);
	if (us > 1000000 || n == 0) {
		rb_raise(rb_eArgError, "Stalls are up to a second, every 1 or more callbacks");
	}
	atomic_store(&m->stall_every, n);
	atomic_store(&m->stall_us, us);
	return Qnil;
}

/*
 * call-seq:
 *   timing = keep
 *
 * Whether this input keeps timing messages (MIDI time code quarter frames,
 * clock, tick, active sensing; see mb_midi_timing_message): true (the
 * default) queues every message; false drops them on JACK's thread,
 * counted in #stats[:timing], so a clock flood never reaches Ruby.
 * MB::Sound::MIDI::Input sets it from its +:timing+ option.
 */
static VALUE jack_midi_set_timing(VALUE self, VALUE keep)
{
	struct jack_midi *m = get_jack_midi(self);
	atomic_store(&m->drop_timing, RTEST(keep) ? 0 : 1);
	return keep;
}

/*
 * True if this input keeps timing messages (see #timing=).
 */
static VALUE jack_midi_timing(VALUE self)
{
	return atomic_load(&get_jack_midi(self)->drop_timing) ? Qfalse : Qtrue;
}

static void init_jack_midi(VALUE fast_audio)
{
	VALUE input = rb_define_class_under(fast_audio, "JackMIDIInput", rb_cObject);
	rb_define_alloc_func(input, jack_midi_alloc);
	rb_define_method(input, "initialize", jack_midi_in_initialize, 3);
	rb_define_method(input, "read", jack_midi_read, 1);
	rb_define_method(input, "read_into", jack_midi_read_into, 1);
	rb_define_method(input, "wake_fd", jack_midi_wake_fd, 0);

	jack_midi_empty_read = rb_obj_freeze(rb_ary_new());
	rb_gc_register_address(&jack_midi_empty_read);
	rb_define_method(input, "close", jack_midi_close, 0);
	rb_define_method(input, "closed?", jack_midi_closed, 0);
	rb_define_method(input, "port_name", jack_midi_port_name, 0);
	rb_define_method(input, "stats", jack_midi_stats, 0);
	rb_define_method(input, "repeated", jack_midi_repeated, 0);
	rb_define_method(input, "stall", jack_midi_stall, 2);
	rb_define_method(input, "timing=", jack_midi_set_timing, 1);
	rb_define_method(input, "timing?", jack_midi_timing, 0);

	VALUE output = rb_define_class_under(fast_audio, "JackMIDIOutput", rb_cObject);
	rb_define_alloc_func(output, jack_midi_alloc);
	rb_define_method(output, "initialize", jack_midi_out_initialize, 3);
	rb_define_method(output, "write", jack_midi_write, 1);
	rb_define_method(output, "close", jack_midi_close, 0);
	rb_define_method(output, "closed?", jack_midi_closed, 0);
	rb_define_method(output, "port_name", jack_midi_port_name, 0);
	rb_define_method(output, "stats", jack_midi_stats, 0);
	rb_define_method(output, "write_at", jack_midi_write_at, 4);
	rb_define_method(output, "write_group_at", jack_midi_write_group_at, 2);
	rb_define_method(output, "write_after", jack_midi_write_after, 6);
	rb_define_method(output, "discard_timed", jack_midi_discard_timed, 0);
	rb_define_method(output, "max_message", jack_midi_max_message, 0);
	rb_define_method(output, "cap_message", jack_midi_cap_message, 1);
}

void Init_fast_audio(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_audio = rb_define_module_under(sound, "FastAudio");

	cError = rb_define_class_under(fast_audio, "Error", rb_eRuntimeError);

	rb_define_const(fast_audio, "MINIAUDIO_VERSION", rb_str_freeze(rb_str_new_cstr(MA_VERSION_STRING)));
	rb_define_module_function(fast_audio, "enabled_backends", ruby_enabled_backends, 0);
	rb_define_module_function(fast_audio, "devices", ruby_devices, 2);
	rb_define_module_function(fast_audio, "jack_server?", ruby_jack_server, 0);
	rb_define_module_function(fast_audio, "boost_thread_priority", ruby_boost_thread_priority, -1);
	rb_define_module_function(fast_audio, "thread_scheduling", ruby_thread_scheduling, 0);
	rb_define_module_function(fast_audio, "jack_open", ruby_jack_open, -1);
	rb_define_module_function(fast_audio, "jack_info", ruby_jack_info, 0);
	rb_define_module_function(fast_audio, "jack_frame_time", ruby_jack_frame_time, 0);
	rb_define_module_function(fast_audio, "jack_set_buffer_size", ruby_jack_set_buffer_size, 1);
	rb_define_module_function(fast_audio, "jack_period_changes", ruby_jack_period_changes, 0);
	rb_define_module_function(fast_audio, "jack_close", ruby_jack_close, 0);
	rb_define_module_function(fast_audio, "jack_lost?", ruby_jack_lost, 0);
	rb_define_module_function(fast_audio, "jack_generation", ruby_jack_generation, 0);
	rb_define_module_function(fast_audio, "jack_graph_changes", ruby_jack_graph_changes, 0);
	rb_define_module_function(fast_audio, "jack_wait_graph", ruby_jack_wait_graph, 2);
	rb_define_module_function(fast_audio, "jack_wake_graph", ruby_jack_wake_graph, 0);
	rb_define_module_function(fast_audio, "jack_remembered", ruby_jack_remembered, 0);
	rb_define_module_function(fast_audio, "jack_forget", ruby_jack_forget, -1);
	rb_define_module_function(fast_audio, "jack_stall", ruby_jack_stall, 2);
	rb_define_module_function(fast_audio, "jack_stall_shutdown", ruby_jack_stall_shutdown, 1);
	rb_define_module_function(fast_audio, "timed_midi_probe", ruby_timed_midi_probe, 1);
	rb_define_module_function(fast_audio, "jack_frame_log", ruby_jack_frame_log, 1);
	rb_define_module_function(fast_audio, "jack_ports", ruby_jack_ports, 3);
	rb_define_module_function(fast_audio, "jack_connect", ruby_jack_connect, 2);
	rb_define_module_function(fast_audio, "jack_disconnect", ruby_jack_disconnect, 2);
	rb_define_module_function(fast_audio, "jack_connections", ruby_jack_connections, 1);
	rb_define_const(fast_audio, "JACK_PORT_IS_INPUT", INT2NUM(MB_JACK_PORT_IS_INPUT));
	rb_define_const(fast_audio, "JACK_PORT_IS_OUTPUT", INT2NUM(MB_JACK_PORT_IS_OUTPUT));
	rb_define_const(fast_audio, "JACK_PORT_IS_PHYSICAL", INT2NUM(MB_JACK_PORT_IS_PHYSICAL));

	VALUE playback = rb_define_class_under(fast_audio, "Playback", rb_cObject);
	rb_define_alloc_func(playback, playback_alloc);
	rb_define_method(playback, "initialize", playback_initialize, -1);
	rb_define_method(playback, "jack_ports", playback_jack_ports, 0);
	rb_define_method(playback, "jack_clock", playback_jack_clock, 0);
	rb_define_method(playback, "jack_frame_of", playback_jack_frame_of, 1);
	rb_define_method(playback, "max_queue", playback_max_queue, 0);
	rb_define_method(playback, "queue_limit=", playback_set_queue_limit, 1);
	rb_define_method(playback, "write", playback_write, 1);
	rb_define_method(playback, "end_stream", playback_end_stream, 0);
	rb_define_method(playback, "trace_start", playback_trace_start, -1);
	rb_define_method(playback, "trace_stop", playback_trace_stop, 0);
	rb_define_method(playback, "trace?", playback_trace_p, 0);
	rb_define_method(playback, "trace_drain", playback_trace_drain, 0);
	rb_define_method(playback, "trace_stats", playback_trace_stats, 0);
	rb_define_method(playback, "close", playback_close, 0);
	rb_define_method(playback, "closed?", playback_closed, 0);
	rb_define_method(playback, "stopped?", playback_stopped, 0);
	rb_define_method(playback, "stop_device", playback_stop_device, 0);
	rb_define_method(playback, "stalled?", playback_stalled, 0);
	rb_define_method(playback, "stall_timeout", playback_stall_timeout, 0);
	rb_define_method(playback, "stall_timeout=", playback_set_stall_timeout, 1);
	rb_define_method(playback, "hold_device=", playback_set_hold_device, 1);
	rb_define_method(playback, "sample_rate", playback_sample_rate, 0);
	rb_define_method(playback, "device_rate", playback_device_rate, 0);
	rb_define_method(playback, "resampling?", playback_resampling, 0);
	rb_define_method(playback, "period", playback_period, 0);
	rb_define_method(playback, "period=", playback_set_period, 1);
	rb_define_method(playback, "underruns", playback_underruns, 0);
	rb_define_method(playback, "audio_thread_scheduling", playback_audio_thread_scheduling, 0);
	rb_define_method(playback, "periods", playback_periods, 0);
	rb_define_method(playback, "device_name", playback_device_name, 0);
	rb_define_method(playback, "backend", playback_backend, 0);
	rb_define_method(playback, "device_channels", playback_device_channels, 0);
	rb_define_method(playback, "queue_limit", playback_queue_limit, 0);
	rb_define_method(playback, "stats", playback_stats, 0);
	rb_define_method(playback, "repeated", playback_repeated, 0);
	rb_define_method(playback, "captured", playback_captured, 0);

	VALUE capture = rb_define_class_under(fast_audio, "Capture", rb_cObject);
	rb_define_alloc_func(capture, capture_alloc);
	rb_define_method(capture, "initialize", capture_initialize, -1);
	rb_define_method(capture, "jack_ports", capture_jack_ports, 0);
	rb_define_method(capture, "read", capture_read, 1);
	rb_define_method(capture, "close", capture_close, 0);
	rb_define_method(capture, "closed?", capture_closed, 0);
	rb_define_method(capture, "stopped?", capture_stopped, 0);
	rb_define_method(capture, "sample_rate", capture_sample_rate, 0);
	rb_define_method(capture, "device_rate", capture_device_rate, 0);
	rb_define_method(capture, "resampling?", capture_resampling, 0);
	rb_define_method(capture, "period", capture_period, 0);
	rb_define_method(capture, "periods", capture_periods, 0);
	rb_define_method(capture, "device_name", capture_device_name, 0);
	rb_define_method(capture, "backend", capture_backend, 0);
	rb_define_method(capture, "channels", capture_channels, 0);
	rb_define_method(capture, "queue_limit", capture_queue_limit, 0);
	rb_define_method(capture, "stats", capture_stats, 0);
	rb_define_method(capture, "repeated", capture_repeated, 0);

	init_jack_midi(fast_audio);
	init_concealer(fast_audio);
}
