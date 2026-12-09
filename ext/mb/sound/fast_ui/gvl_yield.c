/*
 * MB::Sound::FastUI::GVLYield: background threads that give the GVL to a
 * priority thread (the Session's render thread) as soon as it wants it
 * (ui-wave-perf-1 round 3; design/notes/sound_design_ui.md, "The workers
 * yield").
 *
 * Ruby moves the GVL from a running thread to a waiting one only at the
 * timer's interrupt (RUBY_THREAD_TIMESLICE, 10 ms in mb-sound's shebang)
 * or when the running thread blocks or calls Thread.pass.  A preview worker
 * building a copy of a voice runs Ruby for 10-30 ms without blocking, so
 * the render thread, woken for its next buffer, waited up to a timeslice.
 *
 * Here a Ruby internal thread event hook (ruby/thread.h) watches the
 * priority thread and the registered yielder threads.  When the priority
 * thread becomes READY (wants the GVL) while a yielder holds it, a kicker
 * pthread (not a Ruby thread) triggers a postponed job; Ruby runs the job
 * on the thread holding the GVL at its next interrupt check (a method
 * return or loop branch: microseconds in Ruby code), and the job, if that
 * thread is a yielder and the priority thread still waits, calls
 * rb_thread_schedule(), which hands the GVL over (the same switch the
 * timer makes, only sooner).  The trigger comes from the kicker because
 * rb_postponed_job_trigger marks the calling thread's execution context
 * when it has one: from the hook it would mark the waiting render thread
 * itself.  While the priority thread still waits the kicker triggers again
 * every KICK_RETRY_NS (a long C call has no interrupt check until it
 * returns; a job run before the waiter queued switches nothing).
 *
 * The kicker's own scheduling (Linux; fixes-26): it follows the priority
 * thread's.  Under load a normal-priority kicker waited 5-12 ms for a CPU
 * before it could trigger the job, and again after each retry's sleep, so
 * a realtime render thread (RenderPriority: SCHED_FIFO below the audio
 * thread) still got the GVL late.  The hook reads the priority thread's
 * scheduling on that thread (mb_sched_read_self, at most every
 * SCHED_CHECK_NS, at a READY event: no guessing, as the audio thread's is
 * read in its callback), and the kicker takes SCHED_FIFO one below a
 * realtime priority thread (at least 1; nice -10 if refused, else normal)
 * and normal otherwise, or with AUDIO_RENDER_PRIORITY=0 (RenderPriority's
 * switch, read when the priority thread is set).  It changes only after a
 * kick episode, off the handover's path.  Never spinning: every wait is
 * the semaphore or a KICK_RETRY_NS sleep, at most KICK_RETRIES kicks per
 * wake.  macOS keeps a normal kicker.
 *
 * Scheduling, not computation: no Ruby mirror (Kernels::UNMIRRORED).  The
 * hook and kicker run only while a priority thread is set and at least
 * one yielder is registered.  The thread table is written with the GVL
 * held and read by the hook and kicker with atomic loads.  A forked child
 * turns everything off (its kicker thread doesn't exist there).
 */
#include <stdint.h>
#include <string.h>
#include <time.h>
#include <errno.h>
#include <pthread.h>
#ifdef __APPLE__
#include <dispatch/dispatch.h>
#else
#include <semaphore.h>
#endif

#include <ruby.h>
#include <ruby/thread.h>
#include <ruby/debug.h>

#include "mb_thread_sched.h"

#define YIELD_SLOTS 16
#define KICK_RETRY_NS 200000
#define KICK_RETRIES 50

// How often the hook reads the priority thread's scheduling (a READY
// event's two system calls at most this often; the render thread raises
// its priority once it starts, after it was followed).
#define SCHED_CHECK_NS 50000000LL

// The nice value the kicker asks for when realtime is refused
// (RenderPriority::NICE).
#define KICKER_NICE -10

// Recent handovers' timings (GVLYield.timings): the post that woke the
// kicker to its first kick, and that kick to the handover.
#define TIMING_SLOTS 1024

static VALUE yield_priority = Qnil;
static VALUE yield_threads[YIELD_SLOTS]; // Qnil (0 never used: Qfalse) when empty

static int priority_waiting; // the priority thread is READY, not yet RESUMED
static int yielder_holds; // a yielder holds the GVL (RESUMED, not yet SUSPENDED)
static int kicker_running;
static int forked_child;

static uint64_t stat_kicks;
static uint64_t stat_yields;
static uint64_t stat_retries;
static uint64_t stat_wakeups;
static int64_t kick_ns; // when the current wait's first kick was triggered (0: none)
static uint64_t stat_late1; // handovers more than 1 ms after their first kick
static uint64_t stat_late2; // ... more than 2 ms
static int64_t stat_late_max_ns;

static int64_t post_ns; // when the hook first posted since the kicker last woke (0: none)
static int64_t kick_post_ns; // the post that led to the current wait's first kick
static uint64_t timing_head;
static int64_t timing_wake_ns[TIMING_SLOTS];
static int64_t timing_handover_ns[TIMING_SLOTS];

// The priority thread's scheduling (packed, mb_sched_read_self; 0 until
// read), when the hook last read it, whether it must read it at the next
// READY, whether AUDIO_RENDER_PRIORITY=0 keeps the kicker normal, and
// the kicker's own scheduling (packed, read by the kicker after a change).
// Linux only: unused statics fail clang's -Werror on macOS.
#ifndef __APPLE__
static int priority_sched;
static int64_t priority_sched_ns;
static int priority_sched_stale;
static int kicker_rt_off;
static int kicker_sched;
#endif

// The late log (GVLYield.late_log; a diagnostic, off until asked): for each
// handover more than 1 ms after its first kick, when it happened, how late,
// the thread, and its innermost Ruby frames (rb_profile_frames) at the
// interrupt check that ran the job: the frame that called the C function
// (or allocated into the GC step) that checked no interrupts, at its line.
#define LATE_SLOTS 128
#define LATE_DEPTH 8
static int late_on;
static uint64_t late_head;
static int64_t late_at_ns[LATE_SLOTS];
static int64_t late_by_ns[LATE_SLOTS];
static int late_depth[LATE_SLOTS];
static int late_lines[LATE_SLOTS][LATE_DEPTH];
static VALUE late_store = Qnil; // [thread, frame * LATE_DEPTH] * LATE_SLOTS, preallocated

// The kicker's wake-up.  macOS has no unnamed POSIX semaphores (sem_init is
// deprecated there and fails with ENOSYS, and clang's -Werror rejects the
// call), so it uses a dispatch semaphore; Linux keeps sem_t.
#ifdef __APPLE__
static dispatch_semaphore_t kick_sem;
static inline int kick_sem_init(void) { kick_sem = dispatch_semaphore_create(0); return kick_sem ? 0 : -1; }
static inline void kick_sem_wait(void) { dispatch_semaphore_wait(kick_sem, DISPATCH_TIME_FOREVER); }
static inline void kick_sem_post(void) { dispatch_semaphore_signal(kick_sem); }
#else
static sem_t kick_sem;
static inline int kick_sem_init(void) { return sem_init(&kick_sem, 0, 0); }
static inline void kick_sem_wait(void) { while (sem_wait(&kick_sem) != 0 && errno == EINTR) { } }
static inline void kick_sem_post(void) { sem_post(&kick_sem); }
#endif
static pthread_t kick_thread;
static rb_postponed_job_handle_t yield_job_handle = POSTPONED_JOB_HANDLE_INVALID;
static rb_internal_thread_event_hook_t *yield_hook;

#define LOAD(x) __atomic_load_n(&(x), __ATOMIC_ACQUIRE)
#define STORE(x, v) __atomic_store_n(&(x), (v), __ATOMIC_RELEASE)
#define ADD(x, v) __atomic_fetch_add(&(x), (v), __ATOMIC_RELAXED)
#define XCHG(x, v) __atomic_exchange_n(&(x), (v), __ATOMIC_ACQ_REL)

static int64_t mono_ns(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (int64_t)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static int yield_is_yielder(VALUE thread)
{
	for (int i = 0; i < YIELD_SLOTS; i++) {
		if (LOAD(yield_threads[i]) == thread) {
			return 1;
		}
	}
	return 0;
}

// The postponed job (GVL held, at an interrupt check of the running thread).
static void yield_job(void *data)
{
	if (!LOAD(priority_waiting) || !yield_is_yielder(rb_thread_current())) {
		return;
	}
	ADD(stat_yields, 1);
	int64_t k = LOAD(kick_ns);
	if (k) {
		// (how long the holder ran on after the first kick: a long C call
		// or a GC step checks no interrupts)
		int64_t late = mono_ns() - k;
		int64_t p = LOAD(kick_post_ns);
		int t = (int)(timing_head++ % TIMING_SLOTS);
		timing_wake_ns[t] = p ? k - p : -1;
		timing_handover_ns[t] = late;
		if (late > 1000000) {
			ADD(stat_late1, 1);
		}
		if (late > 2000000) {
			ADD(stat_late2, 1);
		}
		if (late > LOAD(stat_late_max_ns)) {
			STORE(stat_late_max_ns, late);
		}
		if (late > 1000000 && late_on) {
			// (the GVL is held: the store's slots are written in place, no
			// allocation)
			int i = (int)(late_head++ % LATE_SLOTS);
			VALUE frames[LATE_DEPTH];
			int n = rb_profile_frames(0, LATE_DEPTH, frames, late_lines[i]);
			late_at_ns[i] = k + late;
			late_by_ns[i] = late;
			late_depth[i] = n;
			long base = (long)i * (LATE_DEPTH + 1);
			rb_ary_store(late_store, base, rb_thread_current());
			for (int j = 0; j < LATE_DEPTH; j++) {
				rb_ary_store(late_store, base + 1 + j, j < n ? frames[j] : Qnil);
			}
		}
		STORE(kick_ns, 0);
	}
	rb_thread_schedule();
}

#ifndef __APPLE__
// The kicker's scheduling for a priority thread scheduled +packed+: the
// SCHED_FIFO priority one below a realtime one (at least 1), or 0 for
// normal.
static int kicker_priority_for(int packed)
{
	if (LOAD(kicker_rt_off)) {
		return 0;
	}
	int p = mb_sched_realtime_priority(packed);
	if (p <= 0) {
		return 0;
	}
	return p > 1 ? p - 1 : 1;
}

// Called by the kicker after a wake: follows the priority thread's
// scheduling (*applied: the priority the kicker last asked for; -1 at its
// start, so the first call always sets it).
static void kicker_follow(int *applied)
{
	int want = kicker_priority_for(LOAD(priority_sched));
	if (want == *applied) {
		return;
	}
	if (want > 0) {
		char got[160];
		mb_sched_boost_self(want, KICKER_NICE, got, sizeof(got));
	} else {
		mb_sched_normal_self();
	}
	*applied = want;
	STORE(kicker_sched, mb_sched_read_self());
}
#endif

static void *yield_kicker(void *arg)
{
	struct timespec retry = { 0, KICK_RETRY_NS };
#ifndef __APPLE__
	int applied = -1;
	kicker_follow(&applied);
#endif
	while (1) {
		kick_sem_wait();
		ADD(stat_wakeups, 1);
		if (!LOAD(kicker_running)) {
			break;
		}
		int64_t posted = XCHG(post_ns, 0);
		for (int k = 0; k < KICK_RETRIES && LOAD(kicker_running) && LOAD(priority_waiting) && LOAD(yielder_holds); k++) {
			if (k == 0) {
				ADD(stat_kicks, 1);
				STORE(kick_post_ns, posted);
				STORE(kick_ns, mono_ns());
			} else {
				ADD(stat_retries, 1);
			}
			rb_postponed_job_trigger(yield_job_handle);
			nanosleep(&retry, NULL);
		}
#ifndef __APPLE__
		// (after the kicks: a change of scheduling costs this wake nothing)
		kicker_follow(&applied);
#endif
	}
	return NULL;
}

// Wakes the kicker (from the hook), noting when for the timings.
static void kick_post(void)
{
	int64_t zero = 0;
	__atomic_compare_exchange_n(&post_ns, &zero, mono_ns(), 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
	kick_sem_post();
}

// The event hook (on the thread with the event, without the GVL).
static void yield_event(rb_event_flag_t event, const rb_internal_thread_event_data_t *data, void *user_data)
{
	if (LOAD(forked_child)) {
		return;
	}
	VALUE thread = data->thread;
	if (thread == LOAD(yield_priority)) {
		if (event & RUBY_INTERNAL_THREAD_EVENT_READY) {
			STORE(priority_waiting, 1);
			if (LOAD(yielder_holds)) {
				kick_post();
			}
#ifndef __APPLE__
			// (the hook runs on the priority thread: its own scheduling,
			// read at most every SCHED_CHECK_NS)
			int64_t now = mono_ns();
			if (LOAD(priority_sched_stale) || now - LOAD(priority_sched_ns) >= SCHED_CHECK_NS) {
				STORE(priority_sched_ns, now);
				STORE(priority_sched_stale, 0);
				int packed = mb_sched_read_self();
				if (packed != LOAD(priority_sched)) {
					STORE(priority_sched, packed);
					kick_sem_post(); // (the kicker follows it)
				}
			}
#endif
		} else if (event & RUBY_INTERNAL_THREAD_EVENT_RESUMED) {
			STORE(priority_waiting, 0);
		}
		return;
	}
	if (!yield_is_yielder(thread)) {
		return;
	}
	if (event & RUBY_INTERNAL_THREAD_EVENT_EXITED) {
		// (a yielder that ends leaves the table; its slot is written by
		// no one else while it holds the thread's VALUE)
		for (int i = 0; i < YIELD_SLOTS; i++) {
			if (LOAD(yield_threads[i]) == thread) {
				STORE(yield_threads[i], Qnil);
			}
		}
		STORE(yielder_holds, 0);
		return;
	}
	if (event & RUBY_INTERNAL_THREAD_EVENT_RESUMED) {
		STORE(yielder_holds, 1);
		if (LOAD(priority_waiting)) {
			kick_post();
		}
	} else if (event & RUBY_INTERNAL_THREAD_EVENT_SUSPENDED) {
		STORE(yielder_holds, 0);
	}
}

static void yield_atfork_child(void)
{
	forked_child = 1;
	kicker_running = 0;
}

// Brings the hook's two flags up to date from a call that holds the GVL
// (the table or the priority thread just changed).  The hook learns them
// only from thread events, and the events before a change say nothing
// about it: a thread that joins itself (a painter's first frame,
// Internal.yielding_to_render) was RESUMED before it was a yielder, so its
// first hold went unkicked for a whole timeslice (10 ms, 5 of 5 runs;
// fixes-19), and a priority thread that became READY before the hook
// started (a new Session's render thread wanting its first buffers while
// the warm-up worker starts) was never seen waiting.  The calling thread
// holds the GVL, so whether a yielder holds it is known; whether the
// priority thread waits is not, so it is assumed until that thread's next
// RESUMED (at worst a yielder hands the GVL over once for nothing).
static void yield_sync_flags(int priority_changed)
{
	if (!LOAD(kicker_running)) {
		return;
	}
	STORE(yielder_holds, yield_is_yielder(rb_thread_current()));
	VALUE priority = LOAD(yield_priority);
	if (priority_changed && !NIL_P(priority) && priority != rb_thread_current()) {
		STORE(priority_waiting, 1);
	}
	if (LOAD(priority_waiting) && LOAD(yielder_holds)) {
		kick_post();
	}
}

static int yield_count(void)
{
	int n = 0;
	for (int i = 0; i < YIELD_SLOTS; i++) {
		n += yield_threads[i] != Qnil;
	}
	return n;
}

// Starts or stops the hook and kicker to match the table (GVL held).
// Returns 1 if it started them.
static int yield_update(void)
{
	int want = !NIL_P(yield_priority) && yield_count() > 0 && !forked_child;
	if (want && !kicker_running) {
		STORE(priority_waiting, 0);
		STORE(yielder_holds, 0);
#ifndef __APPLE__
		STORE(kicker_sched, 0);
#endif
		STORE(kicker_running, 1);
		if (pthread_create(&kick_thread, NULL, yield_kicker, NULL) != 0) {
			STORE(kicker_running, 0);
			rb_raise(rb_eRuntimeError, "GVLYield: could not start the kicker thread");
		}
		yield_hook = rb_internal_thread_add_event_hook(yield_event,
				RUBY_INTERNAL_THREAD_EVENT_READY | RUBY_INTERNAL_THREAD_EVENT_RESUMED | RUBY_INTERNAL_THREAD_EVENT_SUSPENDED |
				RUBY_INTERNAL_THREAD_EVENT_EXITED, NULL);
		return 1;
	} else if (!want && kicker_running) {
		rb_internal_thread_remove_event_hook(yield_hook);
		yield_hook = NULL;
		STORE(kicker_running, 0);
		kick_sem_post();
		pthread_join(kick_thread, NULL);
		STORE(priority_waiting, 0);
		STORE(yielder_holds, 0);
	}
	return 0;
}

static void yield_check_thread(VALUE thread)
{
	if (!rb_obj_is_kind_of(thread, rb_cThread)) {
		rb_raise(rb_eTypeError, "GVLYield: expected a Thread, got %"PRIsVALUE, rb_obj_class(thread));
	}
}

// GVLYield.priority = thread (or nil): the thread the yielders give the GVL to.
static VALUE yield_set_priority(VALUE self, VALUE thread)
{
	if (forked_child) {
		return Qnil;
	}
	if (!NIL_P(thread)) {
		yield_check_thread(thread);
	}
	int changed = LOAD(yield_priority) != thread;
#ifndef __APPLE__
	if (changed) {
		// (the new thread's scheduling is read at its next READY; until
		// then the kicker is normal)
		const char *off = getenv("AUDIO_RENDER_PRIORITY");
		STORE(kicker_rt_off, off != NULL && strcmp(off, "0") == 0);
		STORE(priority_sched, 0);
		STORE(priority_sched_stale, 1);
	}
#endif
	STORE(yield_priority, thread);
	int started = yield_update();
	yield_sync_flags(changed || started);
	return thread;
}

static VALUE yield_get_priority(VALUE self)
{
	return yield_priority;
}

// Frees the slots of yielders that ended (GVL held).  The hook drops a
// yielder at its EXITED event, but the hook runs only while a priority
// thread is set: threads that joined and ended without one (graph
// warming's sandbox workers in a non-realtime Session, previews before
// the song plays) kept their slots, and after 16 of them no thread could
// join (the 2026-11-16 spec:quick failure in patch_render_spec).
static int yield_sweep_dead(void)
{
	int freed = 0;
	static ID id_alive;
	if (!id_alive) {
		id_alive = rb_intern("alive?");
	}
	for (int i = 0; i < YIELD_SLOTS; i++) {
		VALUE t = LOAD(yield_threads[i]);
		if (t != Qnil && !RTEST(rb_funcall(t, id_alive, 0))) {
			STORE(yield_threads[i], Qnil);
			freed++;
		}
	}
	return freed;
}

// GVLYield.add(thread) -> true, or false when the table is full (or in a
// forked child): +thread+ gives the GVL to the priority thread whenever
// that wants it.  Slots of yielders that ended are reused.
static VALUE yield_add(VALUE self, VALUE thread)
{
	yield_check_thread(thread);
	if (forked_child) {
		return Qfalse;
	}
	if (yield_is_yielder(thread)) {
		return Qtrue;
	}
	yield_sweep_dead();
	for (int i = 0; i < YIELD_SLOTS; i++) {
		if (yield_threads[i] == Qnil) {
			STORE(yield_threads[i], thread);
			yield_sync_flags(yield_update());
			return Qtrue;
		}
	}
	return Qfalse;
}

// GVLYield.remove(thread) -> true if it was a yielder.
static VALUE yield_remove(VALUE self, VALUE thread)
{
	int found = 0;
	for (int i = 0; i < YIELD_SLOTS; i++) {
		if (yield_threads[i] == thread) {
			STORE(yield_threads[i], Qnil);
			found = 1;
		}
	}
	if (found) {
		yield_sync_flags(yield_update());
	}
	return found ? Qtrue : Qfalse;
}

// GVLYield.yielders -> Array of the registered threads (those still alive).
static VALUE yield_yielders(VALUE self)
{
	if (yield_sweep_dead()) {
		yield_update();
	}
	VALUE out = rb_ary_new();
	for (int i = 0; i < YIELD_SLOTS; i++) {
		if (yield_threads[i] != Qnil) {
			rb_ary_push(out, yield_threads[i]);
		}
	}
	return out;
}

static VALUE yield_active(VALUE self)
{
	return kicker_running ? Qtrue : Qfalse;
}

// GVLYield.stats -> { kicks:, retries:, yields:, wakeups:, late_1ms:,
// late_2ms:, late_max_ns: } since the
// process started: times the priority thread waited on a yielder (a kick),
// kicks repeated while it still waited, handovers made, times the kicker
// thread woke (it sleeps on a semaphore otherwise), and handovers that came
// more than 1 and 2 ms after their first kick, with the longest (ns): the
// holder was in a C call or a GC step, which check no interrupts.
static VALUE yield_stats(VALUE self)
{
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("kicks")), ULL2NUM(LOAD(stat_kicks)));
	rb_hash_aset(h, ID2SYM(rb_intern("retries")), ULL2NUM(LOAD(stat_retries)));
	rb_hash_aset(h, ID2SYM(rb_intern("yields")), ULL2NUM(LOAD(stat_yields)));
	rb_hash_aset(h, ID2SYM(rb_intern("wakeups")), ULL2NUM(LOAD(stat_wakeups)));
	rb_hash_aset(h, ID2SYM(rb_intern("late_1ms")), ULL2NUM(LOAD(stat_late1)));
	rb_hash_aset(h, ID2SYM(rb_intern("late_2ms")), ULL2NUM(LOAD(stat_late2)));
	rb_hash_aset(h, ID2SYM(rb_intern("late_max_ns")), LL2NUM(LOAD(stat_late_max_ns)));
	return h;
}

// GVLYield.late_log(on = nil) -> Array of [at (monotonic seconds), late
// (seconds), thread, [[label, path, line], ...] innermost first] for the
// handovers recorded since the last call (at most the last 128), oldest
// first; true starts recording, false stops.  A diagnostic for
// bin/ui_bench.rb --late (which calls keep a yielder from handing over).
static VALUE yield_late_log(int argc, VALUE *argv, VALUE self)
{
	VALUE on = argc > 0 ? argv[0] : Qnil;
	VALUE out = rb_ary_new();
	uint64_t head = late_head;
	uint64_t first = head > LATE_SLOTS ? head - LATE_SLOTS : 0;
	for (uint64_t h = first; h < head; h++) {
		int i = (int)(h % LATE_SLOTS);
		long base = (long)i * (LATE_DEPTH + 1);
		VALUE frames = rb_ary_new();
		for (int j = 0; j < late_depth[i]; j++) {
			VALUE f = rb_ary_entry(late_store, base + 1 + j);
			rb_ary_push(frames, rb_ary_new_from_args(3, rb_profile_frame_full_label(f), rb_profile_frame_path(f), INT2NUM(late_lines[i][j])));
		}
		rb_ary_push(out, rb_ary_new_from_args(4, DBL2NUM(late_at_ns[i] / 1e9), DBL2NUM(late_by_ns[i] / 1e9), rb_ary_entry(late_store, base), frames));
	}
	late_head = 0;
	if (!NIL_P(on)) {
		late_on = RTEST(on);
	}
	return out;
}

#ifndef __APPLE__
// A packed scheduling value as [policy, value] (FastAudio.thread_scheduling's
// form), or nil if unknown.
static VALUE yield_sched_to_ruby(int packed)
{
	int policy, value;
	const char *name = mb_sched_unpack(packed, &policy, &value);
	if (name == NULL) {
		return policy < 0 ? Qnil : rb_ary_new_from_args(2, INT2NUM(policy), INT2NUM(value));
	}
	return rb_ary_new_from_args(2, ID2SYM(rb_intern(name)), INT2NUM(value));
}
#endif

// GVLYield.scheduling -> { kicker: [policy, value], priority: [policy,
// value] } on Linux: the kicker thread's scheduling (nil while it isn't
// running or hasn't set it yet) and the priority thread's as the hook last
// read it (nil until its first READY after it was set); {} on macOS.
static VALUE yield_scheduling(VALUE self)
{
	VALUE h = rb_hash_new();
#ifndef __APPLE__
	rb_hash_aset(h, ID2SYM(rb_intern("kicker")), LOAD(kicker_running) ? yield_sched_to_ruby(LOAD(kicker_sched)) : Qnil);
	rb_hash_aset(h, ID2SYM(rb_intern("priority")), yield_sched_to_ruby(LOAD(priority_sched)));
#endif
	return h;
}

// GVLYield.timings(clear = true) -> { wake: [...], handover: [...] }: for
// each of the last (at most 1024) handovers since the last clear, oldest
// first, in seconds: from the hook's post to the kicker's first kick (the
// kicker thread waiting for a CPU; nil when the kick came from an earlier
// post's retries) and from that kick to the handover (fixes-25's "kick to
// handover").  A diagnostic for measurements.
static VALUE yield_timings(int argc, VALUE *argv, VALUE self)
{
	VALUE clear = argc > 0 ? argv[0] : Qtrue;
	uint64_t head = timing_head;
	uint64_t first = head > TIMING_SLOTS ? head - TIMING_SLOTS : 0;
	VALUE wake = rb_ary_new_capa((long)(head - first));
	VALUE handover = rb_ary_new_capa((long)(head - first));
	for (uint64_t h = first; h < head; h++) {
		int i = (int)(h % TIMING_SLOTS);
		rb_ary_push(wake, timing_wake_ns[i] < 0 ? Qnil : DBL2NUM(timing_wake_ns[i] / 1e9));
		rb_ary_push(handover, DBL2NUM(timing_handover_ns[i] / 1e9));
	}
	if (RTEST(clear)) {
		timing_head = 0;
	}
	VALUE h = rb_hash_new();
	rb_hash_aset(h, ID2SYM(rb_intern("wake")), wake);
	rb_hash_aset(h, ID2SYM(rb_intern("handover")), handover);
	return h;
}

void mb_fast_ui_init_gvl_yield(VALUE mFastUI)
{
	late_store = rb_ary_new_capa(LATE_SLOTS * (LATE_DEPTH + 1));
	for (long i = 0; i < LATE_SLOTS * (LATE_DEPTH + 1); i++) {
		rb_ary_push(late_store, Qnil);
	}
	rb_gc_register_address(&late_store);
	for (int i = 0; i < YIELD_SLOTS; i++) {
		yield_threads[i] = Qnil;
	}
	// (global addresses are marked conservatively, so the threads stay
	// alive and are never moved by compaction: the hook compares VALUEs)
	rb_gc_register_address(&yield_priority);
	for (int i = 0; i < YIELD_SLOTS; i++) {
		rb_gc_register_address(&yield_threads[i]);
	}
	if (kick_sem_init() != 0) {
		rb_raise(rb_eRuntimeError, "GVLYield: could not create the kicker's semaphore");
	}
	yield_job_handle = rb_postponed_job_preregister(0, yield_job, NULL);
	if (yield_job_handle == POSTPONED_JOB_HANDLE_INVALID) {
		rb_raise(rb_eRuntimeError, "GVLYield: no postponed job handle");
	}
	pthread_atfork(NULL, NULL, yield_atfork_child);

	VALUE mYield = rb_define_module_under(mFastUI, "GVLYield");
	rb_define_module_function(mYield, "priority=", yield_set_priority, 1);
	rb_define_module_function(mYield, "priority", yield_get_priority, 0);
	rb_define_module_function(mYield, "add", yield_add, 1);
	rb_define_module_function(mYield, "remove", yield_remove, 1);
	rb_define_module_function(mYield, "yielders", yield_yielders, 0);
	rb_define_module_function(mYield, "active?", yield_active, 0);
	rb_define_module_function(mYield, "stats", yield_stats, 0);
	rb_define_module_function(mYield, "late_log", yield_late_log, -1);
	rb_define_module_function(mYield, "scheduling", yield_scheduling, 0);
	rb_define_module_function(mYield, "timings", yield_timings, -1);
}
