require 'shellwords'

RSpec.describe('MB::Sound::FastRecipe', :aggregate_failures) do
  let(:fast) { MB::Sound::FastRecipe }

  include_examples 'loading under GC stress', 'fast_recipe', 'MB::Sound::FastRecipe.respond_to?(:frame_binding)', requires: []

  describe '.frame_binding' do
    it "returns the running block's Binding, which sees locals assigned later" do
      captured = nil
      blk = proc { |x|
        a = x * 2
        captured = fast.frame_binding(RubyVM::InstructionSequence.of(blk))
        c = a + 1
        [a, c]
      }
      expect(blk.call(5)).to eq([10, 11])
      expect(captured).to be_a(Binding)
      expect(captured.local_variables).to include(:x, :a, :c)
      expect(captured.local_variable_get(:c)).to eq(11)
    end

    it 'finds the innermost frame running the block from deeper calls' do
      found = nil
      helper = ->(iseq) { found = fast.frame_binding(iseq) }
      outer = proc { |depth|
        mine = depth
        if depth < 2
          outer.call(depth + 1)
        else
          helper.call(RubyVM::InstructionSequence.of(outer))
        end
        mine
      }
      outer.call(0)
      expect(found.local_variable_get(:mine)).to eq(2)
    end

    # (Ruby 4.1 makes a new InstructionSequence each time one is asked for)
    it 'finds the block it was asked for and no other, by any of its InstructionSequences' do
      found = nil
      outer = nil
      inner = proc {
        in_inner = 1
        found = [inner, outer].map { |b| fast.frame_binding(RubyVM::InstructionSequence.of(b)) }
        in_inner
      }
      outer = proc {
        in_outer = 2
        inner.call
        in_outer
      }
      outer.call
      expect(found.map(&:local_variables).map { |v| v & [:in_inner, :in_outer] }).to eq([[:in_inner], [:in_outer]])
    end

    it 'returns nil for anything but an InstructionSequence' do
      expect([nil, 5, 'x', proc { 1 }, Object.new, binding].map { |v| fast.frame_binding(v) }).to all(be_nil)
    end

    it 'returns nil when no frame runs the code' do
      blk = proc { 1 }
      expect(fast.frame_binding(RubyVM::InstructionSequence.of(blk))).to be_nil
    end

    it 'survives the GC running at every allocation' do
      # In a small process of its own (only the extension loaded): under
      # GC.stress every allocation runs a full GC, which over the spec
      # process's heap took 5-28 s for the same few allocations
      # (test-speed-2)
      so = File.expand_path('../../../../lib/mb/sound/fast_recipe.so', __dir__)
      code = <<~RUBY
        require ARGV[0]
        blk = proc { |x| y = x + 1; GC.stress = true; b = MB::Sound::FastRecipe.frame_binding(RubyVM::InstructionSequence.of(blk)); GC.stress = false; [b, y] }
        b, y = blk.call(1)
        p(b.local_variable_get(:y) == y && y == 2)
      RUBY
      out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`

      expect($?).to be_success, out
      expect(out.lines.last.to_s.strip).to eq('true'), out
    end
  end
end
