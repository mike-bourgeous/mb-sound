/*
 * Thread scheduling on Linux, shared by the Session's render thread
 * (fast_audio: FastAudio.boost_thread_priority, and the audio thread's
 * scheduling read in the device callbacks), the latency probe's thread
 * (fast_latency), and GVLYield's kicker thread (fast_ui: one below a
 * realtime render thread).  macOS has its own calls (QoS classes, the time
 * constraint policy) in each extension; nothing here is used there.
 *
 * Realtime is asked with SCHED_RESET_ON_FORK, so threads and processes the
 * boosted thread starts (a reconnect's thread started by a render thread
 * whose output went away, a starter child) begin at normal priority
 * instead of inheriting SCHED_FIFO (measured 2026-12-06 with Ruby 4.0: a
 * Thread.new from a SCHED_FIFO thread was SCHED_FIFO too).
 *
 * (C)2026 Mike Bourgeous
 */
#ifndef MB_THREAD_SCHED_H
#define MB_THREAD_SCHED_H

#ifndef __APPLE__

#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>

#ifndef SCHED_RESET_ON_FORK
#define SCHED_RESET_ON_FORK 0x40000000
#endif

// What mb_sched_boost_self obtained.
#define MB_SCHED_NORMAL 0
#define MB_SCHED_NICE 1
#define MB_SCHED_REALTIME 2

// Set in a packed scheduling value (mb_sched_read_self) once it is known.
#define MB_SCHED_KNOWN 0x40000000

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
 * The calling thread's scheduling packed into an int for an atomic store:
 * MB_SCHED_KNOWN, the policy (without SCHED_RESET_ON_FORK) in bits 16-23,
 * and in bits 0-15 the realtime priority (SCHED_FIFO, SCHED_RR) or the
 * nice value plus 256 (other policies).  0 if it can't be read.  Two
 * system calls on the calling thread (sched_getscheduler and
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

	return MB_SCHED_KNOWN | (policy & 0xff) << 16 | (value & 0xffff);
}

/*
 * Puts the calling thread back to SCHED_OTHER at nice 0 (lowering a
 * thread's priority never needs privileges).  Returns 0, or -1 if either
 * call failed.
 */
static inline int mb_sched_normal_self(void)
{
	struct sched_param sp = { .sched_priority = 0 };
	int r = sched_setscheduler(0, SCHED_OTHER, &sp);
	if (setpriority(PRIO_PROCESS, 0, 0) != 0) {
		r = -1;
	}
	return r;
}

/*
 * Unpacks a packed scheduling value (mb_sched_read_self): returns the
 * policy's name ("fifo", "rr", "other", "batch", "idle"), or NULL for an
 * unknown value or an unnamed policy (then *policy_out is the number), and
 * writes the realtime priority, or the nice value for the other policies,
 * to *value_out.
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
	case SCHED_FIFO: return "fifo";
	case SCHED_RR: return "rr";
#ifdef SCHED_BATCH
	case SCHED_BATCH: *value_out = value - 256; return "batch";
#endif
#ifdef SCHED_IDLE
	case SCHED_IDLE: *value_out = value - 256; return "idle";
#endif
	case SCHED_OTHER: *value_out = value - 256; return "other";
	default: return NULL;
	}
}

/*
 * The realtime priority in a packed scheduling value (SCHED_FIFO or
 * SCHED_RR), or 0 for any other policy or an unknown value.
 */
static inline int mb_sched_realtime_priority(int packed)
{
	if (!(packed & MB_SCHED_KNOWN)) {
		return 0;
	}
	int policy = (packed >> 16) & 0xff;
	return (policy == SCHED_FIFO || policy == SCHED_RR) ? (packed & 0xffff) : 0;
}

#endif // !__APPLE__

#endif // MB_THREAD_SCHED_H
