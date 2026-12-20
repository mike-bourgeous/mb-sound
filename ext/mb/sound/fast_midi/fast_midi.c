/*
 * MIDI input and output through RtMidi (https://github.com/thestk/rtmidi,
 * vendored 6.0.0, MIT-style license in RtMidi-LICENSE; see README.md for
 * updating it) for MB::Sound::MIDI::Input and MIDI::Output:
 * CoreMIDI on macOS, the ALSA sequencer and JACK MIDI on Linux.
 *
 * RtMidi's own thread hands each incoming message to our callback, which
 * copies it into the input's ring and writes a byte to a wake pipe; Ruby
 * reads the ring (once per audio buffer, or when the pipe is readable:
 * #wake_fd), so no Ruby code runs on a MIDI thread.  Every RtMidi call goes through its C API, which catches
 * C++ exceptions and clears the ok field; those are raised here as
 * FastMIDI::Error.  The C API's msg field points into the destroyed
 * exception, so it is never read; RtMidi prints the details to stderr.
 *
 * (C)2026 Mike Bourgeous
 */
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdint.h>

#include <ruby.h>

#include "rtmidi_c.h"
#include "rtmidi_build.h"
#include "mb_midi_read.h"


// The longest message (e.g. SysEx) read at once, unless Input.new is given
// another size.  RtMidi's C API reports a longer message's size without
// copying it (the message is gone from its queue then), so #read drops
// such messages and counts them (#dropped) instead of reading past the
// buffer.  An ESQ-1/SQ-80 bank dump is 8166 bytes.
#define MAX_MESSAGE 65536

// The largest buffer Input.new accepts (16 MiB)
#define MAX_MESSAGE_LIMIT (16 * 1024 * 1024)

// The most messages one #read returns
#define MAX_MESSAGES 4096

static VALUE cError;

// The shared result of a #read that found nothing (frozen: an idle poll
// allocates nothing).
static VALUE empty_read;

static VALUE api_to_sym(enum RtMidiApi api)
{
	const char *name = rtmidi_api_name(api);
	return name ? ID2SYM(rb_intern(name)) : Qnil;
}

// A Symbol or String API name (:core, :alsa, :jack) or nil for RtMidi's
// choice.
static enum RtMidiApi sym_to_api(VALUE api)
{
	if (NIL_P(api)) {
		return RTMIDI_API_UNSPECIFIED;
	}

	VALUE name = rb_funcall(api, rb_intern("to_s"), 0);
	enum RtMidiApi result = rtmidi_compiled_api_by_name(StringValueCStr(name));
	if (result == RTMIDI_API_UNSPECIFIED) {
		rb_raise(rb_eArgError, "MIDI API %s is not compiled in (see FastMIDI.compiled_apis)", StringValueCStr(name));
	}

	return result;
}

// Raises FastMIDI::Error with +what+ if the last RtMidi call failed.
static void check(RtMidiPtr device, const char *what)
{
	if (device == NULL) {
		rb_raise(cError, "%s failed", what);
	}
	if (!device->ok) {
		rb_raise(cError, "%s failed (see RtMidi's message above)", what);
	}
}

// Frees +device+ (an input if +input+, else an output) and raises
// FastMIDI::Error saying +what+ failed.
NORETURN(static void fail(RtMidiPtr device, int input, const char *what));
static void fail(RtMidiPtr device, int input, const char *what)
{
	if (device != NULL) {
		if (input) {
			rtmidi_in_free(device);
		} else {
			rtmidi_out_free(device);
		}
	}
	rb_raise(cError, "%s failed (see RtMidi's message above)", what);
}

// Returns an Array of the port names of +device+.
static VALUE port_names(RtMidiPtr device)
{
	unsigned int count = rtmidi_get_port_count(device);
	check(device, "Listing MIDI ports");

	VALUE names = rb_ary_new_capa(count);
	for (unsigned int i = 0; i < count; i++) {
		int length = 0;
		rtmidi_get_port_name(device, i, NULL, &length);
		if (length <= 0) {
			rb_ary_push(names, rb_utf8_str_new_cstr(""));
			continue;
		}

		char *buf = ALLOCA_N(char, length + 1);
		rtmidi_get_port_name(device, i, buf, &length);
		buf[length < 0 ? 0 : length] = 0;
		rb_ary_push(names, rb_utf8_str_new_cstr(buf));
	}

	return names;
}

// port_names for rb_protect, which passes a VALUE.
static VALUE protected_port_names(VALUE device)
{
	return port_names((RtMidiPtr)device);
}

/*
 * call-seq:
 *   MB::Sound::FastMIDI.compiled_apis -> [:alsa, :jack]
 *
 * The MIDI APIs this build supports, in RtMidi's order of preference.
 */
static VALUE ruby_compiled_apis(VALUE self)
{
	enum RtMidiApi apis[RTMIDI_API_NUM];
	int count = rtmidi_get_compiled_api(apis, RTMIDI_API_NUM);

	VALUE list = rb_ary_new();
	for (int i = 0; i < count; i++) {
		rb_ary_push(list, api_to_sym(apis[i]));
	}

	return list;
}

/*
 * call-seq:
 *   MB::Sound::FastMIDI.input_ports(api, client_name) -> [name, ...]
 *
 * Lists the MIDI input ports (sources) +api+ (a Symbol, or nil for
 * RtMidi's choice) can open.  Raises FastMIDI::Error if the API can't
 * start (e.g. :jack without a running JACK server).
 */
static VALUE ruby_input_ports(VALUE self, VALUE api, VALUE client_name)
{
	RtMidiInPtr device = rtmidi_in_create(sym_to_api(api), StringValueCStr(client_name), 100);
	if (device == NULL || !device->ok) {
		fail(device, 1, "Starting MIDI input");
	}

	int state;
	VALUE names = rb_protect(protected_port_names, (VALUE)device, &state);
	rtmidi_in_free(device);
	if (state) {
		rb_jump_tag(state);
	}

	return names;
}


/* Input -------------------------------------------------------------------- */

// An input's messages pass from RtMidi's thread (its callback) to Ruby
// through a ring of its own (midi-wait-c-1): each message a header (its
// delta, a double, and its length) and its bytes; RtMidi's thread only
// copies and writes one byte to a wake pipe (never Ruby, never malloc),
// so a reader can wait on the pipe's read end (#wake_fd) instead of
// polling.
#define RING_HEADER (sizeof(double) + sizeof(uint32_t))

struct midi_input {
	RtMidiInPtr device;
	pid_t pid;
	unsigned char *buf;
	size_t buf_size; // bytes in buf: the longest message #read returns
	atomic_size_t dropped; // messages lost: longer than buf_size, or the ring full

	unsigned char *ring;
	size_t ring_size;
	atomic_size_t write_pos; // (RtMidi's thread)
	atomic_size_t read_pos;  // (Ruby's)
	int wake[2];             // the pipe: [read end, write end], or -1
	atomic_int wake_pending; // a byte is in the pipe (or about to be)

	// Timing messages (mb_midi_timing_message): dropped here unless kept
	// (#timing=), counted, and their deltas carried into the next kept
	// message's, so the kept messages' times stay exact
	atomic_int drop_timing;
	atomic_size_t timing;
	double skipped_delta;    // (RtMidi's thread)
};

// Copies +n+ bytes into the ring at +pos+ (wrapping).
static void ring_write(struct midi_input *in, size_t pos, const void *src, size_t n)
{
	size_t at = pos % in->ring_size;
	size_t first = in->ring_size - at < n ? in->ring_size - at : n;
	memcpy(in->ring + at, src, first);
	if (first < n) {
		memcpy(in->ring, (const unsigned char *)src + first, n - first);
	}
}

// Copies +n+ bytes out of the ring at +pos+ (wrapping).
static void ring_read(struct midi_input *in, size_t pos, void *dst, size_t n)
{
	size_t at = pos % in->ring_size;
	size_t first = in->ring_size - at < n ? in->ring_size - at : n;
	memcpy(dst, in->ring + at, first);
	if (first < n) {
		memcpy((unsigned char *)dst + first, in->ring, n - first);
	}
}

// RtMidi's thread: one message (its delta as #read gives it).  Never Ruby.
static void input_callback(double delta, const unsigned char *message, size_t size, void *data)
{
	struct midi_input *in = data;
	if (size == 0) {
		return;
	}
	if (atomic_load_explicit(&in->drop_timing, memory_order_relaxed) && mb_midi_timing_message(message, size)) {
		in->skipped_delta += delta;
		atomic_fetch_add_explicit(&in->timing, 1, memory_order_relaxed);
		return;
	}
	delta += in->skipped_delta;
	in->skipped_delta = 0;
	size_t wp = atomic_load_explicit(&in->write_pos, memory_order_relaxed);
	size_t rp = atomic_load_explicit(&in->read_pos, memory_order_acquire);
	if (size > in->buf_size || in->ring_size - (wp - rp) < RING_HEADER + size) {
		atomic_fetch_add_explicit(&in->dropped, 1, memory_order_relaxed);
		return;
	}
	uint32_t len = (uint32_t)size;
	ring_write(in, wp, &delta, sizeof(double));
	ring_write(in, wp + sizeof(double), &len, sizeof(uint32_t));
	ring_write(in, wp + RING_HEADER, message, size);
	atomic_store_explicit(&in->write_pos, wp + RING_HEADER + size, memory_order_release);

	if (in->wake[1] >= 0 && atomic_exchange(&in->wake_pending, 1) == 0) {
		char b = 1;
		ssize_t r = write(in->wake[1], &b, 1); // (non-blocking: a full pipe wakes a reader already)
		(void)r;
	}
}

// Empties the wake pipe and clears its flag (the reader, before reading
// the ring: a message pushed after this writes another byte).
static void wake_drain(struct midi_input *in)
{
	if (in->wake[0] < 0) {
		return;
	}
	char junk[64];
	while (read(in->wake[0], junk, sizeof(junk)) > 0) {
	}
	atomic_store(&in->wake_pending, 0);
}

static void input_release(struct midi_input *in)
{
	// A forked child has no RtMidi thread to stop; leave the copy alone.
	if (in->device != NULL && in->pid == getpid()) {
		rtmidi_in_cancel_callback(in->device);
		mb_rtmidi_jack_release(in->device, 1);
		rtmidi_close_port(in->device);
		rtmidi_in_free(in->device);
	}
	in->device = NULL;
	for (int i = 0; i < 2; i++) {
		if (in->wake[i] >= 0 && in->pid == getpid()) {
			close(in->wake[i]);
		}
		in->wake[i] = -1;
	}
}

static void input_free(void *ptr)
{
	struct midi_input *in = ptr;
	input_release(in);
	free(in->buf);
	free(in->ring);
	free(in);
}

static const rb_data_type_t input_type = {
	.wrap_struct_name = "MB::Sound::FastMIDI::Input",
	.function = {
		.dmark = NULL,
		.dfree = input_free,
		.dsize = NULL,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static VALUE input_alloc(VALUE klass)
{
	struct midi_input *in = calloc(1, sizeof(struct midi_input));
	if (in == NULL) {
		rb_raise(rb_eNoMemError, "Could not allocate MIDI input");
	}
	in->pid = getpid();
	in->wake[0] = in->wake[1] = -1;
	return TypedData_Wrap_Struct(klass, &input_type, in);
}

static struct midi_input *get_input(VALUE self)
{
	struct midi_input *in;
	TypedData_Get_Struct(self, struct midi_input, &input_type, in);
	if (in->pid != getpid()) {
		rb_raise(rb_eIOError, "This MIDI input was opened by another process (pid %d)", (int)in->pid);
	}
	if (in->device == NULL) {
		rb_raise(rb_eIOError, "This MIDI input is closed");
	}
	return in;
}

/*
 * call-seq:
 *   Input.new(api, client_name, port_index, port_name, queue_size, max_message = 65536)
 *
 * Opens MIDI input through +api+ (a Symbol, or nil for RtMidi's choice)
 * as client +client_name+.  With an Integer +port_index+ (see
 * FastMIDI.input_ports), connects to that source and names our port
 * +port_name+; with nil, creates a virtual port named +port_name+ that
 * other programs (DAWs, connection managers) connect to.  +queue_size+
 * messages are buffered between #read calls.  SysEx is received; timing
 * messages (MIDI time code, clock, tick, active sensing) are dropped unless
 * #timing= keeps them.  Messages longer than +max_message+
 * bytes (1 to 16 MiB) are dropped by #read and counted by #dropped.
 */
static VALUE input_initialize(int argc, VALUE *argv, VALUE self)
{
	VALUE api, client_name, port_index, port_name, queue_size, max_message;
	rb_scan_args(argc, argv, "51", &api, &client_name, &port_index, &port_name, &queue_size, &max_message);

	struct midi_input *in;
	TypedData_Get_Struct(self, struct midi_input, &input_type, in);
	if (in->device != NULL) {
		rb_raise(cError, "MIDI input is already open");
	}

	unsigned int queue = NUM2UINT(queue_size);
	if (queue < 1) {
		rb_raise(rb_eArgError, "Queue size must be positive");
	}

	size_t buf_size = NIL_P(max_message) ? MAX_MESSAGE : NUM2SIZET(max_message);
	if (buf_size < 1 || buf_size > MAX_MESSAGE_LIMIT) {
		rb_raise(rb_eArgError, "The longest MIDI message must be 1 to %d bytes", MAX_MESSAGE_LIMIT);
	}

	// A second initialize after a failed open reuses the struct
	free(in->buf);
	in->buf = malloc(buf_size);
	if (in->buf == NULL) {
		in->buf_size = 0;
		rb_raise(rb_eNoMemError, "Could not allocate the MIDI message buffer");
	}
	in->buf_size = buf_size;
	atomic_store(&in->dropped, 0);
	atomic_store(&in->drop_timing, 1);
	atomic_store(&in->timing, 0);
	in->skipped_delta = 0;

	// The ring between RtMidi's thread and #read: +queue+ messages of 64
	// bytes, and room for one of the longest
	free(in->ring);
	in->ring_size = (size_t)queue * 64 + buf_size + RING_HEADER;
	in->ring = malloc(in->ring_size);
	if (in->ring == NULL) {
		in->ring_size = 0;
		rb_raise(rb_eNoMemError, "Could not allocate the MIDI input queue");
	}
	atomic_store(&in->write_pos, 0);
	atomic_store(&in->read_pos, 0);
	atomic_store(&in->wake_pending, 0);
	if (in->wake[0] < 0) {
		if (pipe(in->wake) != 0) {
			in->wake[0] = in->wake[1] = -1;
			rb_sys_fail("Creating the MIDI input's wake pipe");
		}
		for (int i = 0; i < 2; i++) {
			fcntl(in->wake[i], F_SETFL, fcntl(in->wake[i], F_GETFL) | O_NONBLOCK);
			fcntl(in->wake[i], F_SETFD, FD_CLOEXEC);
		}
	}

	RtMidiInPtr device = rtmidi_in_create(sym_to_api(api), StringValueCStr(client_name), queue);
	if (device == NULL || !device->ok) {
		fail(device, 1, "Starting MIDI input");
	}
	in->device = device;

	if (NIL_P(port_index)) {
		rtmidi_open_virtual_port(device, StringValueCStr(port_name));
	} else {
		rtmidi_open_port(device, NUM2UINT(port_index), StringValueCStr(port_name));
	}
	if (!device->ok) {
		input_release(in);
		rb_raise(cError, "Opening the MIDI input port failed (see RtMidi's message above)");
	}

	// (timing messages come through, and input_callback drops them unless
	// #timing= keeps them: RtMidi's own ignoreTypes can't change while
	// messages arrive without losing their deltas)
	rtmidi_in_ignore_types(device, false, false, false);
	rtmidi_in_set_callback(device, input_callback, in);
	if (!device->ok) {
		input_release(in);
		rb_raise(cError, "Setting the MIDI input's callback failed (see RtMidi's message above)");
	}

	RB_GC_GUARD(client_name);
	RB_GC_GUARD(port_name);

	return self;
}

/*
 * call-seq:
 *   input.read -> [[delta_seconds, bytes], ...]
 *
 * Returns the messages received since the last read (without waiting; an
 * empty Array if none), each with the seconds since the previous message
 * and its bytes as a binary String.  A message longer than the input's
 * longest (see Input.new) is dropped and counted (#dropped); the next
 * message's delta still counts from it.
 */
static VALUE input_read(VALUE self)
{
	struct midi_input *in = get_input(self);
	wake_drain(in);
	VALUE messages = Qnil;
	size_t rp = atomic_load_explicit(&in->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&in->write_pos, memory_order_acquire);

	for (int i = 0; i < MAX_MESSAGES && wp - rp >= RING_HEADER; i++) {
		double delta;
		uint32_t len;
		ring_read(in, rp, &delta, sizeof(double));
		ring_read(in, rp + sizeof(double), &len, sizeof(uint32_t));
		ring_read(in, rp + RING_HEADER, in->buf, len);
		rp += RING_HEADER + len;
		if (NIL_P(messages)) {
			messages = rb_ary_new();
		}
		rb_ary_push(messages, rb_ary_new_from_args(2, DBL2NUM(delta), rb_str_new((const char *)in->buf, len)));
	}

	atomic_store_explicit(&in->read_pos, rp, memory_order_release);
	return NIL_P(messages) ? empty_read : messages;
}

/*
 * call-seq:
 *   input.read_into(list) -> count
 *
 * Like #read, into +list+ (an Array the caller keeps): list[0, count] are
 * the messages, [delta_seconds, bytes] each, reusing the pairs and Strings
 * +list+ already holds (see mb_midi_read.h); entries past +count+ are left
 * from earlier reads.  Allocates nothing per message once +list+ is as
 * long as a read's messages.  Copy a String to keep it.
 */
static VALUE input_read_into(VALUE self, VALUE list)
{
	struct midi_input *in = get_input(self);
	Check_Type(list, T_ARRAY);
	rb_check_frozen(list);
	wake_drain(in);
	long count = 0;
	size_t rp = atomic_load_explicit(&in->read_pos, memory_order_relaxed);
	size_t wp = atomic_load_explicit(&in->write_pos, memory_order_acquire);

	while (count < MAX_MESSAGES && wp - rp >= RING_HEADER) {
		double delta;
		uint32_t len;
		ring_read(in, rp, &delta, sizeof(double));
		ring_read(in, rp + sizeof(double), &len, sizeof(uint32_t));
		ring_read(in, rp + RING_HEADER, in->buf, len);
		rp += RING_HEADER + len;
		mb_midi_list_store(list, count++, DBL2NUM(delta), in->buf, len);
	}

	atomic_store_explicit(&in->read_pos, rp, memory_order_release);
	return LONG2NUM(count);
}

/*
 * call-seq:
 *   input.wake_fd -> Integer
 *
 * The read end of a pipe that becomes readable when a message arrives
 * (RtMidi's thread writes a byte; #read and #read_into empty it), for a
 * reader that waits (IO.select, IO#wait_readable) instead of polling.
 * Owned by the input: closed with it.
 */
static VALUE input_wake_fd(VALUE self)
{
	struct midi_input *in = get_input(self);
	return INT2NUM(in->wake[0]);
}

/*
 * The messages lost: longer than the input's longest message (see
 * Input.new), or arriving while its queue was full.
 */
static VALUE input_dropped(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_input(self)->dropped));
}

/*
 * call-seq:
 *   timing = keep
 *
 * Whether this input keeps timing messages (MIDI time code quarter frames,
 * clock, tick, active sensing; see mb_midi_timing_message): false (the
 * default) drops them on RtMidi's thread, counted by #timing_dropped (the
 * next kept message's delta includes theirs); true keeps them.
 */
static VALUE input_set_timing(VALUE self, VALUE keep)
{
	atomic_store(&get_input(self)->drop_timing, RTEST(keep) ? 0 : 1);
	return keep;
}

/* True if this input keeps timing messages (see #timing=). */
static VALUE input_timing(VALUE self)
{
	return atomic_load(&get_input(self)->drop_timing) ? Qfalse : Qtrue;
}

/* Timing messages dropped so far (see #timing=). */
static VALUE input_timing_dropped(VALUE self)
{
	return SIZET2NUM(atomic_load(&get_input(self)->timing));
}

/*
 * call-seq:
 *   FastMIDI.timing_message?(bytes) -> true or false
 *
 * True if +bytes+ (a String) is a timing message the inputs drop (see
 * Input#timing=): for the spec comparing MB::Sound::MIDI::Input.timing_message?,
 * its Ruby mirror.
 */
static VALUE fast_midi_timing_message(VALUE self, VALUE bytes)
{
	StringValue(bytes);
	return mb_midi_timing_message((const unsigned char *)RSTRING_PTR(bytes), (size_t)RSTRING_LEN(bytes)) ? Qtrue : Qfalse;
}

/* The longest message #read returns, in bytes (see Input.new). */
static VALUE input_max_message(VALUE self)
{
	return SIZET2NUM(get_input(self)->buf_size);
}

/* The MIDI API in use, as a Symbol (:core, :alsa, :jack). */
static VALUE input_api(VALUE self)
{
	return api_to_sym(rtmidi_in_get_current_api(get_input(self)->device));
}

/* The MIDI sources this input's API could connect to (see FastMIDI.input_ports). */
static VALUE input_ports(VALUE self)
{
	return port_names(get_input(self)->device);
}

/* Closes the port and stops RtMidi's thread.  Safe to call more than once. */
static VALUE input_close(VALUE self)
{
	struct midi_input *in;
	TypedData_Get_Struct(self, struct midi_input, &input_type, in);
	input_release(in);
	return Qnil;
}

static VALUE input_closed(VALUE self)
{
	struct midi_input *in;
	TypedData_Get_Struct(self, struct midi_input, &input_type, in);
	return in->device == NULL ? Qtrue : Qfalse;
}


/* Test output ---------------------------------------------------------------- */

// A minimal MIDI output (MB::Sound::MIDI::Output): sends raw messages to a
// virtual port or a connected destination.  A fuller MIDI output (clocks,
// scheduling) is part of a later sequence/MIDI/synth overhaul.

static void output_free(void *ptr)
{
	RtMidiOutPtr device = ptr;
	if (device != NULL) {
		mb_rtmidi_jack_release(device, 0);
		rtmidi_close_port(device);
		rtmidi_out_free(device);
	}
}

static const rb_data_type_t output_type = {
	.wrap_struct_name = "MB::Sound::FastMIDI::Output",
	.function = {
		.dmark = NULL,
		.dfree = output_free,
		.dsize = NULL,
	},
	.flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static RtMidiOutPtr get_output(VALUE self)
{
	RtMidiOutPtr device;
	TypedData_Get_Struct(self, struct RtMidiWrapper, &output_type, device);
	if (device == NULL) {
		rb_raise(rb_eIOError, "This MIDI output is closed");
	}
	return device;
}

/*
 * call-seq:
 *   MB::Sound::FastMIDI.output_ports(api, client_name) -> [name, ...]
 *
 * Lists the MIDI destinations +api+ (a Symbol, or nil for RtMidi's choice)
 * can send to.
 */
static VALUE ruby_output_ports(VALUE self, VALUE api, VALUE client_name)
{
	RtMidiOutPtr device = rtmidi_out_create(sym_to_api(api), StringValueCStr(client_name));
	if (device == NULL || !device->ok) {
		fail(device, 0, "Starting MIDI output");
	}

	int state;
	VALUE names = rb_protect(protected_port_names, (VALUE)device, &state);
	rtmidi_out_free(device);
	if (state) {
		rb_jump_tag(state);
	}

	return names;
}

/*
 * call-seq:
 *   Output.new(api, client_name, port_index, port_name) -> output
 *
 * Opens MIDI output through +api+ as client +client_name+: connected to
 * destination +port_index+ (see FastMIDI.output_ports) with our port named
 * +port_name+, or with nil, a virtual source named +port_name+ that other
 * programs connect to.
 */
static VALUE output_new(VALUE klass, VALUE api, VALUE client_name, VALUE port_index, VALUE port_name)
{
	RtMidiOutPtr device = rtmidi_out_create(sym_to_api(api), StringValueCStr(client_name));
	if (device == NULL || !device->ok) {
		fail(device, 0, "Starting MIDI output");
	}

	VALUE self = TypedData_Wrap_Struct(klass, &output_type, device);

	if (NIL_P(port_index)) {
		rtmidi_open_virtual_port(device, StringValueCStr(port_name));
	} else {
		rtmidi_open_port(device, NUM2UINT(port_index), StringValueCStr(port_name));
	}
	if (!device->ok) {
		// Close RtMidi's client now (e.g. a JACK client that connected
		// before the port failed) rather than when GC frees the object, by
		// which time its server may be gone (a JACK client closed after its
		// server stopped crashed libjack's threads)
		DATA_PTR(self) = NULL;
		output_free(device);
		rb_raise(cError, "Opening the MIDI output port failed (see RtMidi's message above)");
	}

	return self;
}

/*
 * call-seq:
 *   output.close -> nil
 *
 * Closes the port and frees the client.  Safe to call more than once.
 */
static VALUE output_close(VALUE self)
{
	RtMidiOutPtr device;
	TypedData_Get_Struct(self, struct RtMidiWrapper, &output_type, device);
	if (device != NULL) {
		DATA_PTR(self) = NULL;
		output_free(device);
	}
	return Qnil;
}

static VALUE output_closed(VALUE self)
{
	return DATA_PTR(self) == NULL ? Qtrue : Qfalse;
}

/* The MIDI API in use, as a Symbol. */
static VALUE output_api(VALUE self)
{
	return api_to_sym(rtmidi_out_get_current_api(get_output(self)));
}

/*
 * call-seq:
 *   output.send_bytes(string) -> nil
 *
 * Sends one MIDI message (its bytes as a String).
 */
static VALUE output_send(VALUE self, VALUE bytes)
{
	RtMidiOutPtr device = get_output(self);
	StringValue(bytes);
	rtmidi_out_send_message(device, (const unsigned char *)RSTRING_PTR(bytes), (int)RSTRING_LEN(bytes));
	check(device, "Sending MIDI");
	return Qnil;
}

void Init_fast_midi(void)
{
	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_midi = rb_define_module_under(sound, "FastMIDI");

	cError = rb_define_class_under(fast_midi, "Error", rb_eRuntimeError);

	empty_read = rb_obj_freeze(rb_ary_new());
	rb_gc_register_address(&empty_read);

	rb_define_const(fast_midi, "RTMIDI_VERSION", rb_str_freeze(rb_str_new_cstr(rtmidi_get_version())));
	rb_define_module_function(fast_midi, "compiled_apis", ruby_compiled_apis, 0);
	rb_define_module_function(fast_midi, "input_ports", ruby_input_ports, 2);
	rb_define_module_function(fast_midi, "output_ports", ruby_output_ports, 2);
	rb_define_module_function(fast_midi, "timing_message?", fast_midi_timing_message, 1);

	VALUE input = rb_define_class_under(fast_midi, "Input", rb_cObject);
	rb_define_alloc_func(input, input_alloc);
	rb_define_method(input, "initialize", input_initialize, -1);
	rb_define_method(input, "read", input_read, 0);
	rb_define_method(input, "read_into", input_read_into, 1);
	rb_define_method(input, "wake_fd", input_wake_fd, 0);
	rb_define_method(input, "dropped", input_dropped, 0);
	rb_define_method(input, "timing=", input_set_timing, 1);
	rb_define_method(input, "timing?", input_timing, 0);
	rb_define_method(input, "timing_dropped", input_timing_dropped, 0);
	rb_define_method(input, "max_message", input_max_message, 0);
	rb_define_method(input, "api", input_api, 0);
	rb_define_method(input, "ports", input_ports, 0);
	rb_define_method(input, "close", input_close, 0);
	rb_define_method(input, "closed?", input_closed, 0);

	VALUE output = rb_define_class_under(fast_midi, "Output", rb_cObject);
	rb_undef_alloc_func(output);
	rb_define_singleton_method(output, "new", output_new, 4);
	rb_define_method(output, "send_bytes", output_send, 1);
	rb_define_method(output, "api", output_api, 0);
	rb_define_method(output, "close", output_close, 0);
	rb_define_method(output, "closed?", output_closed, 0);
}
