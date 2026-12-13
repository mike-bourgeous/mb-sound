/*
 * Reading MIDI messages into a caller's reused Array (midi-read-c-1,
 * 2026-12-13): shared by fast_midi's RtMidi input and fast_audio's JACK
 * MIDI input, whose #read_into(list) fill +list+ with [time, bytes] pairs
 * and return how many they filled.  A pair already at that index (an
 * Array of two whose second is an unfrozen String) is reused, its String
 * resized and written over; only a list that grows gets new pairs.  So a
 * caller polling a busy surface (hundreds of messages a second) allocates
 * nothing per message, and an idle poll nothing at all.  Entries past the
 * count are left from earlier reads: callers read list[0, count] only,
 * and copy a String they keep.
 */
#ifndef MB_MIDI_READ_H
#define MB_MIDI_READ_H

#include <string.h>
#include <ruby.h>
#include <ruby/encoding.h>

// Stores [time, bytes] (bytes: +size+ bytes at +data+, binary) at index
// +idx+ of +list+, reusing the pair there when it can.
static inline void mb_midi_list_store(VALUE list, long idx, VALUE time, const void *data, size_t size)
{
	if (idx < RARRAY_LEN(list)) {
		VALUE pair = RARRAY_AREF(list, idx);
		if (RB_TYPE_P(pair, T_ARRAY) && !OBJ_FROZEN(pair) && RARRAY_LEN(pair) == 2) {
			VALUE str = RARRAY_AREF(pair, 1);
			if (RB_TYPE_P(str, T_STRING) && !OBJ_FROZEN(str)) {
				rb_str_modify(str); // (independent of any shared copy a caller made)
				rb_str_resize(str, (long)size);
				memcpy(RSTRING_PTR(str), data, size);
				rb_ary_store(pair, 0, time);
				return;
			}
		}
	}
	VALUE str = rb_str_new((const char *)data, (long)size);
	rb_enc_associate(str, rb_ascii8bit_encoding());
	rb_ary_store(list, idx, rb_ary_new_from_args(2, time, str));
}

#endif
