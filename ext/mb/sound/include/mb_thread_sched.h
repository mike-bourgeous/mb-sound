/*
 * Thread scheduling, shared by the Session's render thread (fast_audio:
 * FastAudio.boost_thread_priority, and the audio thread's scheduling read
 * in the device callbacks), the latency probe's thread (fast_latency), and
 * GVLYield's kicker thread (fast_ui: it follows a realtime render thread).
 *
 * Linux: SCHED_FIFO, asked with SCHED_RESET_ON_FORK, so threads and
 * processes the boosted thread starts (a reconnect's thread started by a
 * render thread whose output went away, a starter child) begin at normal
 * priority instead of inheriting SCHED_FIFO (measured 2026-12-06 with Ruby
 * 4.0: a Thread.new from a SCHED_FIFO thread was SCHED_FIFO too); nice as
 * the fallback.
 *
 * macOS (mac-render-rt-1, 2026-12-09): the Mach time-constraint policy
 * (THREAD_TIME_CONSTRAINT_POLICY: the realtime band, which needs no
 * privileges), with the user-interactive QoS class as the fallback.  Only
 * Mach calls and pthread/qos.h: the thread's port comes from
 * mach_thread_self() (deallocated after each use), not
 * pthread_mach_thread_np(), which strict feature macros (fast_ui's
 * -D_XOPEN_SOURCE) hide.  Files including this on macOS define
 * _DARWIN_C_SOURCE before their first include, for pthread/qos.h.
 *
 * A thread's scheduling packs into an int for atomic stores
 * (mb_sched_read_self): MB_SCHED_KNOWN, the policy in bits 16-23 (Linux's
 * own policy numbers; MB_SCHED_TIME_CONSTRAINT and MB_SCHED_QOS on macOS),
 * and a value in bits 0-15 (Linux: the realtime priority, or the nice
 * value plus 256; macOS: the constraint in microseconds, or the QoS
 * class).
 *
 * Everything here is static inline in a header, so clang's -Werror on
 * macOS never sees an unused static function.
 *
 * (C)2026 Mike Bourgeous
 */
#ifndef MB_THREAD_SCHED_H
#define MB_THREAD_SCHED_H

#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <pthread/qos.h>
#else
#include <sched.h>
#include <sys/resource.h>
#include <unistd.h>
#endif

// What mb_sched_boost_self / mb_sched_time_constraint_self obtained:
// realtime, a lesser boost (Linux: a nice value; macOS: the
// user-interactive QoS class), or nothing.
#define MB_SCHED_NORMAL 0
#define MB_SCHED_NICE 1
#define MB_SCHED_REALTIME 2

// Set in a packed scheduling value (mb_sched_read_self) once it is known.
#define MB_SCHED_KNOWN 0x40000000

// macOS policies in a packed value (above Linux's policy numbers).
#define MB_SCHED_TIME_CONSTRAINT 0x80
#define MB_SCHED_QOS 0x81

// A packed scheduling value: MB_SCHED_KNOWN, +policy+ in bits 16-23, and
// +value+ in bits 0-15.
static inline int mb_sched_pack(int policy, int value)
{
	return MB_SCHED_KNOWN | (policy & 0xff) << 16 | (value & 0xffff);
}

#ifdef __APPLE__

// The longest computation the time-constraint policy accepts: XNU refuses
// one over max_rt_quantum (50 ms) with KERN_INVALID_ARGUMENT.
#define MB_SCHED_TC_MAX_COMPUTATION_NS 50000000LL

// Mach absolute time's units (mach_timebase_info), read once per
// extension.  The denominator is stored last with release order, so a
// reader that sees it also sees the numerator.
static inline void mb_sched_timebase(uint32_t *numer, uint32_t *denom)
{
	static uint32_t tb_numer;
	static uint32_t tb_denom;
	uint32_t d = __atomic_load_n(&tb_denom, __ATOMIC_ACQUIRE);
	if (d != 0) {
		*numer = __atomic_load_n(&tb_numer, __ATOMIC_RELAXED);
		*denom = d;
		return;
	}
	mach_timebase_info_data_t tb;
	if (mach_timebase_info(&tb) != KERN_SUCCESS || tb.numer == 0 || tb.denom == 0) {
		tb.numer = 1;
		tb.denom = 1;
	}
	__atomic_store_n(&tb_numer, tb.numer, __ATOMIC_RELAXED);
	__atomic_store_n(&tb_denom, tb.denom, __ATOMIC_RELEASE);
	*numer = tb.numer;
	*denom = tb.denom;
}

// Mach absolute time units to nanoseconds (split to keep the product in
// 64 bits).
static inline int64_t mb_sched_abs_to_ns(uint64_t abs)
{
	uint32_t numer, denom;
	mb_sched_timebase(&numer, &denom);
	return (int64_t)((abs / denom) * numer + (abs % denom) * numer / denom);
}

// Nanoseconds (not negative) to Mach absolute time units.
static inline uint64_t mb_sched_ns_to_abs(int64_t ns)
{
	uint32_t numer, denom;
	mb_sched_timebase(&numer, &denom);
	uint64_t n = ns > 0 ? (uint64_t)ns : 0;
	return (n / numer) * denom + (n % numer) * denom / numer;
}

/*
 * Gives the calling thread the user-interactive QoS class (no privileges
 * needed; not realtime) and writes what it got to +out+: "QoS
 * user-interactive", with +why+ in parentheses if given (the reason
 * realtime wasn't obtained), or "normal (...)".  Returns MB_SCHED_NICE or
 * MB_SCHED_NORMAL.
 */
static inline int mb_sched_qos_self(const char *why, char *out, size_t len)
{
	int r = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
	if (r == 0) {
		if (why != NULL) {
			snprintf(out, len, "QoS user-interactive (%s)", why);
		} else {
			snprintf(out, len, "QoS user-interactive");
		}
		return MB_SCHED_NICE;
	}
	snprintf(out, len, "normal (%s%sQoS refused: %s)", why ? why : "", why ? "; " : "", strerror(r));
	return MB_SCHED_NORMAL;
}

/*
 * Puts the calling thread in the time-constraint policy for work that
 * arrives every +period_ns+: computation half the period (at most 50 ms),
 * constraint the period, preemptible.  Writes what it got to +out+:
 * "time-constraint (period 5.33 ms, computation 2.67 ms, constraint 5.33
 * ms)", or where the kernel refuses it the user-interactive QoS class
 * ("QoS user-interactive (time-constraint refused: kern_return_t 4)").
 * Returns MB_SCHED_REALTIME, MB_SCHED_NICE (QoS), or MB_SCHED_NORMAL.
 *
 * Half the period, as Chromium's realtime audio threads ask by default
 * (OptimizedRealtimeThreadingMac: busy 0.5, busy limit 1.0, preemptible),
 * and the least XNU grants anyway: thread_policy_set raises a computation
 * under half the constraint to half (osfmk/kern/thread_policy.c).  A
 * thread that runs far past what it asked is demoted to normal priority
 * for a while (Apple's Kernel Programming Guide, "Mach Scheduling and
 * Thread Interfaces"; XNU's realtime fail-safe), so a graph too heavy for
 * its buffer can't take a CPU from the rest of the system for good.
 * Never blocks.
 */
static inline int mb_sched_time_constraint_self(int64_t period_ns, char *out, size_t len)
{
	char why[96];
	if (period_ns <= 0) {
		return mb_sched_qos_self("time-constraint not tried: no period", out, len);
	}

	int64_t computation_ns = period_ns / 2;
	if (computation_ns > MB_SCHED_TC_MAX_COMPUTATION_NS) {
		computation_ns = MB_SCHED_TC_MAX_COMPUTATION_NS;
	}
	uint64_t period = mb_sched_ns_to_abs(period_ns);
	uint64_t computation = mb_sched_ns_to_abs(computation_ns);
	if (period > UINT32_MAX) {
		snprintf(why, sizeof(why), "time-constraint not tried: a period of %.0f ms is too long", period_ns / 1e6);
		return mb_sched_qos_self(why, out, len);
	}

	thread_time_constraint_policy_data_t pol;
	pol.period = (uint32_t)period;
	pol.computation = (uint32_t)computation;
	pol.constraint = (uint32_t)period;
	pol.preemptible = 1; // (not TRUE: ruby.h redefines it as true)
	mach_port_t self = mach_thread_self();
	kern_return_t kr = thread_policy_set(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&pol,
			THREAD_TIME_CONSTRAINT_POLICY_COUNT);
	mach_port_deallocate(mach_task_self(), self);
	if (kr == KERN_SUCCESS) {
		snprintf(out, len, "time-constraint (period %.2f ms, computation %.2f ms, constraint %.2f ms)",
				period_ns / 1e6, computation_ns / 1e6, period_ns / 1e6);
		return MB_SCHED_REALTIME;
	}
	snprintf(why, sizeof(why), "time-constraint refused: kern_return_t %d", (int)kr);
	return mb_sched_qos_self(why, out, len);
}

/*
 * The calling thread's scheduling, packed (see the top): the
 * time-constraint policy with its constraint in microseconds (at most
 * 65535), else its QoS class.  0 if it can't be read.  A few Mach calls
 * that never block, so a realtime callback may call it now and then.
 */
static inline int mb_sched_read_self(void)
{
	thread_time_constraint_policy_data_t pol;
	mach_msg_type_number_t count = THREAD_TIME_CONSTRAINT_POLICY_COUNT;
	boolean_t get_default = FALSE;
	mach_port_t self = mach_thread_self();
	kern_return_t kr = thread_policy_get(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&pol, &count, &get_default);
	mach_port_deallocate(mach_task_self(), self);
	if (kr == KERN_SUCCESS && !get_default) {
		int64_t us = mb_sched_abs_to_ns(pol.constraint) / 1000;
		return mb_sched_pack(MB_SCHED_TIME_CONSTRAINT, us < 1 ? 1 : us > 0xffff ? 0xffff : (int)us);
	}

	qos_class_t qos = QOS_CLASS_UNSPECIFIED;
	int relative = 0;
	if (pthread_get_qos_class_np(pthread_self(), &qos, &relative) != 0) {
		return 0;
	}
	return mb_sched_pack(MB_SCHED_QOS, (int)qos);
}

/*
 * Puts the calling thread back in the standard (timeshare) policy, out of
 * the time-constraint policy.  Its QoS class stays.  Returns 0, or -1 if
 * the call failed.
 */
static inline int mb_sched_normal_self(void)
{
	thread_standard_policy_data_t pol;
	memset(&pol, 0, sizeof(pol));
	mach_port_t self = mach_thread_self();
	kern_return_t kr = thread_policy_set(self, THREAD_STANDARD_POLICY, (thread_policy_t)&pol, THREAD_STANDARD_POLICY_COUNT);
	mach_port_deallocate(mach_task_self(), self);
	return kr == KERN_SUCCESS ? 0 : -1;
}

// The name of a QoS class ("user_interactive", ...), or NULL.
static inline const char *mb_sched_qos_name(int qos)
{
	switch (qos) {
	case QOS_CLASS_USER_INTERACTIVE: return "user_interactive";
	case QOS_CLASS_USER_INITIATED: return "user_initiated";
	case QOS_CLASS_DEFAULT: return "default";
	case QOS_CLASS_UTILITY: return "utility";
	case QOS_CLASS_BACKGROUND: return "background";
	case QOS_CLASS_UNSPECIFIED: return "unspecified";
	default: return NULL;
	}
}

#else // Linux

#ifndef SCHED_RESET_ON_FORK
#define SCHED_RESET_ON_FORK 0x40000000
#endif

/*
 * Gives the calling thread SCHED_FIFO +rt_priority+ if it is positive
 * (with SCHED_RESET_ON_FORK), else, or if that is refused, nice +nice+ if
 * it is nonzero (Linux nice values are per thread; who = 0 is the calling
 * thread).  Writes what the thread got to +out+: "SCHED_FIFO 40",
 * "nice -10 (SCHED_FIFO 40: Operation not permitted)", or "normal (...)".
 * Returns MB_SCHED_REALTIME, MB_SCHED_NICE, or MB_SCHED_NORMAL.  Never
 * blocks; refusals come from RLIMIT_RTPRIO / RLIMIT_NICE without
 * CAP_SYS_NICE.
 */
static inline int mb_sched_boost_self(int rt_priority, int nice, char *out, size_t len)
{
	char why[96] = "";
	if (rt_priority > 0) {
		struct sched_param sp = { .sched_priority = rt_priority };
		// (pid 0: the calling thread on Linux)
		if (sched_setscheduler(0, SCHED_FIFO | SCHED_RESET_ON_FORK, &sp) == 0) {
			snprintf(out, len, "SCHED_FIFO %d", rt_priority);
			return MB_SCHED_REALTIME;
		}
		snprintf(why, sizeof(why), "SCHED_FIFO %d: %s", rt_priority, strerror(errno));
	}
	if (nice != 0) {
		if (setpriority(PRIO_PROCESS, 0, nice) == 0) {
			snprintf(out, len, "nice %d (%s)", nice, why[0] ? why : "realtime not tried");
			return MB_SCHED_NICE;
		}
		int e = errno;
		snprintf(out, len, "normal (%s%snice %d: %s)", why, why[0] ? "; " : "", nice, strerror(e));
		return MB_SCHED_NORMAL;
	}
	snprintf(out, len, "normal (%s)", why[0] ? why : "nothing tried");
	return MB_SCHED_NORMAL;
}

/*
 * The calling thread's scheduling, packed (see the top): the policy
 * (without SCHED_RESET_ON_FORK) and the realtime priority (SCHED_FIFO,
 * SCHED_RR) or the nice value plus 256 (other policies).  0 if it can't be
 * read.  Two system calls on the calling thread (sched_getscheduler and
 * sched_getparam or getpriority), never blocking, so a realtime callback
 * may call it now and then; glibc's pthread_getschedparam would cache a
 * value another process (rtkit, chrt) later changes.
 */
static inline int mb_sched_read_self(void)
{
	int policy = sched_getscheduler(0);
	if (policy < 0) {
		return 0;
	}
	policy &= ~SCHED_RESET_ON_FORK;

	int value;
	if (policy == SCHED_FIFO || policy == SCHED_RR) {
		struct sched_param sp;
		if (sched_getparam(0, &sp) != 0) {
			return 0;
		}
		value = sp.sched_priority;
	} else {
		errno = 0;
		int n = getpriority(PRIO_PROCESS, 0);
		if (n == -1 && errno != 0) {
			return 0;
		}
		value = n + 256;
	}

	return mb_sched_pack(policy, value);
}

/*
 * Puts the calling thread back to SCHED_OTHER at the process's nice value
 * (its main thread's: what a new thread starts with).  Returns 0, or -1 if
 * either call failed.
 *
 * Two things the first version got wrong (it asked for plain SCHED_OTHER
 * at nice 0; found on the Linux desktop, 2026-12-12, where a kicker
 * thread stayed at SCHED_FIFO 1 for good):
 * - The kernel refuses to CLEAR SCHED_RESET_ON_FORK for a thread without
 *   CAP_SYS_NICE in the initial user namespace (EPERM: an ordinary user
 *   with an rtprio limit, a rootless container), and mb_sched_boost_self
 *   sets it.  So leaving realtime keeps the flag when the thread has it
 *   (on a SCHED_OTHER thread it only means a forked child starts at
 *   nice 0 if this one's is negative).
 * - Nice 0 is a raise for a process started under `nice`, which needs
 *   RLIMIT_NICE or the capability; the process's own value never does
 *   (from the boost's fallback nice it is a step down or none).
 */
static inline int mb_sched_normal_self(void)
{
	struct sched_param sp = { .sched_priority = 0 };
	int policy = sched_getscheduler(0);
	int keep = policy >= 0 ? (policy & SCHED_RESET_ON_FORK) : 0;
	int r = sched_setscheduler(0, SCHED_OTHER | keep, &sp);

	errno = 0;
	int nice = getpriority(PRIO_PROCESS, (id_t)getpid());
	if (nice == -1 && errno != 0) {
		nice = 0;
	}
	if (setpriority(PRIO_PROCESS, 0, nice) != 0) {
		r = -1;
	}
	return r;
}

#endif // __APPLE__

/*
 * Unpacks a packed scheduling value (mb_sched_read_self): returns the
 * policy's name (Linux: "fifo", "rr", "other", "batch", "idle"; macOS:
 * "time_constraint", "qos"), or NULL for an unknown value or an unnamed
 * policy (then *policy_out is the number), and writes the value to
 * *value_out: the realtime priority, or the nice value for Linux's other
 * policies; the constraint in microseconds, or the QoS class, on macOS.
 */
static inline const char *mb_sched_unpack(int packed, int *policy_out, int *value_out)
{
	*policy_out = -1;
	*value_out = 0;
	if (!(packed & MB_SCHED_KNOWN)) {
		return NULL;
	}
	int policy = (packed >> 16) & 0xff;
	int value = packed & 0xffff;
	*policy_out = policy;
	*value_out = value;
	switch (policy) {
#ifdef __APPLE__
	case MB_SCHED_TIME_CONSTRAINT: return "time_constraint";
	case MB_SCHED_QOS: return "qos";
#else
	case SCHED_FIFO: return "fifo";
	case SCHED_RR: return "rr";
#ifdef SCHED_BATCH
	case SCHED_BATCH: *value_out = value - 256; return "batch";
#endif
#ifdef SCHED_IDLE
	case SCHED_IDLE: *value_out = value - 256; return "idle";
#endif
	case SCHED_OTHER: *value_out = value - 256; return "other";
#endif
	default: return NULL;
	}
}

/*
 * The scheduling a helper thread takes to follow a thread scheduled
 * +packed+ (mb_sched_read_self), for mb_sched_follow_apply, or 0 (normal)
 * when that thread isn't realtime.  Linux: SCHED_FIFO one below a
 * SCHED_FIFO or SCHED_RR thread (at least 1).  macOS: the same time
 * constraint as a time-constraint thread (its constraint in microseconds,
 * used as the helper's period).  macOS has no priorities within the
 * realtime band to stay below: its realtime threads run earliest deadline
 * first (a wake's deadline is its constraint later), and the helper this
 * is for (GVLYield's kicker) runs only while the thread it follows waits
 * for Ruby's lock, so the two don't compete for a CPU.
 */
static inline int mb_sched_follow_want(int packed)
{
	if (!(packed & MB_SCHED_KNOWN)) {
		return 0;
	}
	int policy = (packed >> 16) & 0xff;
	int value = packed & 0xffff;
#ifdef __APPLE__
	return policy == MB_SCHED_TIME_CONSTRAINT && value > 0 ? value : 0;
#else
	if ((policy != SCHED_FIFO && policy != SCHED_RR) || value <= 0) {
		return 0;
	}
	return value > 1 ? value - 1 : 1;
#endif
}

/*
 * Gives the calling thread the scheduling +want+ from
 * mb_sched_follow_want (Linux: SCHED_FIFO +want+, with nice +nice+ as the
 * fallback; macOS: the time-constraint policy for a period of +want+
 * microseconds, with QoS as the fallback), or for 0 puts it back to
 * normal.
 */
static inline void mb_sched_follow_apply(int want, int nice)
{
	if (want > 0) {
		char got[192];
#ifdef __APPLE__
		(void)nice;
		mb_sched_time_constraint_self((int64_t)want * 1000, got, sizeof(got));
#else
		mb_sched_boost_self(want, nice, got, sizeof(got));
#endif
	} else {
		mb_sched_normal_self();
	}
}

#ifdef RUBY_RUBY_H
/*
 * A packed scheduling value as [policy, value]: Symbols :fifo, :rr,
 * :other, :batch, :idle on Linux, with the realtime priority or the nice
 * value; :time_constraint with the constraint in microseconds, or :qos
 * with the class's name (:user_interactive, ...), on macOS.  [number,
 * value] for an unnamed policy, nil if unknown.  Defined only where ruby.h
 * comes before this header.
 */
static inline VALUE mb_sched_to_ruby(int packed)
{
	int policy, value;
	const char *name = mb_sched_unpack(packed, &policy, &value);
	if (name == NULL) {
		return policy < 0 ? Qnil : rb_ary_new_from_args(2, INT2NUM(policy), INT2NUM(value));
	}
	VALUE v = INT2NUM(value);
#ifdef __APPLE__
	if (policy == MB_SCHED_QOS && mb_sched_qos_name(value) != NULL) {
		v = ID2SYM(rb_intern(mb_sched_qos_name(value)));
	}
#endif
	return rb_ary_new_from_args(2, ID2SYM(rb_intern(name)), v);
}
#endif // RUBY_RUBY_H

#endif // MB_THREAD_SCHED_H
