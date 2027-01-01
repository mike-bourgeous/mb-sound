/*
 * FastRecipe: the binding of a running block's frame, for graph recipes
 * (MB::Sound::GraphNode::Recipe.trace_locals).
 *
 * Recipes name objects after the local variables of the build blocks that
 * made them (synth lanes, feedback loops, ...).  They used to read the
 * locals with a TracePoint(:b_return) targeted at the block, but enabling
 * any TracePoint makes YJIT throw away all of its compiled code
 * (invalidate_everything), so every graph built while something played
 * (a scene change in a live set) made the render thread recompile
 * everything it ran: 50-120 ms buffers right after each build (scene-build
 * branch, 2026-10-12).
 *
 * Instead the recorder asks for the Binding of the block's frame while the
 * block runs (at its first recorded call), through the VM's public debug
 * inspector API, and reads the locals from that Binding once the block has
 * returned: a Binding shares its frame's environment, so it sees the final
 * values, as the TracePoint did at b_return.
 */
#include <ruby.h>
#include <ruby/debug.h>

struct mb_fr_find {
	VALUE iseq;
	VALUE result;
};

static VALUE iseq_class; // RubyVM::InstructionSequence

// The code a RubyVM::InstructionSequence stands for, or NULL if +iseq+ isn't
// one.  Ruby 4.0 gives the same object each time a block's is asked for, 4.1
// a new one, equal to no other, so the objects can't be compared.  Ruby has
// no public way from the object to its code: this reads the one pointer it
// holds (iseqw_new in Ruby's iseq.c, alike in 4.0 and 4.1).  The pointer is
// good until the next allocation (compaction moves code).
static const void *mb_fr_code(VALUE iseq)
{
	if (!RB_TYPE_P(iseq, T_DATA) || !RTYPEDDATA_P(iseq) || rb_obj_class(iseq) != iseq_class) {
		return NULL;
	}

	void *const *held = RTYPEDDATA_GET_DATA(iseq);
	return held == NULL ? NULL : *held;
}

static VALUE mb_fr_inspect(const rb_debug_inspector_t *dc, void *data)
{
	struct mb_fr_find *f = data;
	VALUE locations = rb_debug_inspector_backtrace_locations(dc);
	long count = RARRAY_LEN(locations);

	for (long i = 0; i < count; i++) {
		VALUE iseq = rb_debug_inspector_frame_iseq_get(dc, i);
		const void *code = mb_fr_code(iseq);
		if (code != NULL && code == mb_fr_code(f->iseq)) {
			f->result = rb_debug_inspector_frame_binding_get(dc, i);
			break;
		}
	}

	return Qnil;
}

/*
 * call-seq:
 *   MB::Sound::FastRecipe.frame_binding(iseq) -> Binding or nil
 *
 * The Binding of the innermost frame on the current thread's stack running
 * +iseq+ (a RubyVM::InstructionSequence, e.g. of a block), or nil if no
 * frame runs it.
 */
static VALUE ruby_frame_binding(VALUE self, VALUE iseq)
{
	struct mb_fr_find f = { .iseq = iseq, .result = Qnil };
	rb_debug_inspector_open(mb_fr_inspect, &f);
	return f.result;
}

void Init_fast_recipe(void)
{
	iseq_class = rb_path2class("RubyVM::InstructionSequence");
	rb_gc_register_mark_object(iseq_class);

	VALUE mb = rb_define_module("MB");
	VALUE sound = rb_define_module_under(mb, "Sound");
	VALUE fast_recipe = rb_define_module_under(sound, "FastRecipe");

	rb_define_module_function(fast_recipe, "frame_binding", ruby_frame_binding, 1);
}
