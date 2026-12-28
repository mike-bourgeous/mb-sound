# Note-level edits (clip-editor-1): Clip#edit, Kit#edit, and NoteEdit's
# ops, each returning a literal (events(...)) that loads back to the same
# events; a seeded walk of random edits checks the invariants every op
# keeps.
RSpec.describe(MB::Sound::Sequence::NoteEdit) do
  include BufferSizeHelpers

  let(:edit) { MB::Sound::Sequence::NoteEdit }
  let(:riff) { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4.acc, MB::Sound::G4.n4).n8.loop }
  let(:beat) { MB::Sound.grid(16, bd: 'x...x...', sd: '....X...') }

  # [start, length, value, velocity] of each event.
  def rows(clip) = clip.events.map { |e| e.to_row.first(4) }

  # The clip text loaded back: through the graph document loader (no eval)
  # and through Ruby.
  def loaded(text)
    [MB::Sound::GraphIO.load(text), MB::Sound.module_eval(text)]
  end

  describe 'each op' do
    it 'moves notes by an amount, wrapping in loops (the last 64th before the end as an early downbeat)' do
      expect(rows(riff.edit(move: 1/16r, notes: 0))[0]).to eq([1/16r, 1/8r, 60, 0.75])
      expect(riff.edit(move: -1/16r, notes: 0).events.last.start).to eq(7/16r) # (a 16th early wraps to the end)
      early = riff.edit(move: -1/128r, notes: 0)
      expect(early.events.first.start).to eq(-1/128r)
      expect(riff.edit(move: 1.n4, notes: 2).events.map(&:start)).to eq([0r, 0r, 1/8r]) # (G4 at 1/4 + 1/4 wraps to 0)
      once = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8
      expect(once.edit(move: 1r, notes: 0).events.map(&:start)).to eq([1/8r, 1/4r - edit::MIN_LENGTH]) # (one-shots stay inside)
      expect(once.edit(move: -1r, notes: 1).events.map(&:start)).to eq([0r, 0r])
    end

    it 'lengthens and shortens notes, never below MIN_LENGTH' do
      expect(rows(riff.edit(lengthen: 1/16r, notes: [0, 2])).map { |r| r[1] }).to eq([3/16r, 1/8r, 5/16r])
      expect(riff.edit(lengthen: -1r, notes: 1).events[1].length).to eq(edit::MIN_LENGTH)
      # (a tied one's last step no longer than what is left of it: it sounded
      # for less than nothing, and its code didn't load)
      tied = MB::Sound.seq(MB::Sound::C3, MB::Sound::T, MB::Sound::D3).n4.legato(0.25).edit(lengthen: -3/8r, notes: 0).events[0]
      expect([tied.length, tied.last, tied.sounds]).to eq([1/8r, 1/8r, 1/32r])
    end

    it 'transposes, sets velocities, and marks the picked notes' do
      expect(rows(riff.edit(transpose: 2, notes: 0..1)).map { |r| r[2] }).to eq([62, 66, 67])
      expect(rows(riff.edit(velocity: 0.5)).map { |r| r[3] }).to eq([0.5, 0.5, 0.5])
      acc = riff.edit(accent: true, notes: 0)
      expect([acc.events[0].accented, acc.events[0].velocity]).to eq([true, 1.0])
      off = riff.edit(accent: false, notes: 1)
      expect([off.events[1].accented, off.events[1].velocity]).to eq([nil, 0.75])
      slid = riff.edit(slide: true, notes: 0)
      expect([slid.events[0].slid, slid.events[0].length]).to eq([true, 1/8r * 51/50r])
      expect(slid.edit(slide: false, notes: 0).events[0].slid).to be_nil
      expect(riff.edit(flam: true, notes: 2).events[2].flam).to eq(true)
      expect(riff.edit(flam: 0.02, notes: 2).edit(flam: false, notes: 2).events[2].flam).to be_nil
    end

    it 'adds, deletes, duplicates, quantizes, and shifts' do
      added = riff.edit(add: [3/8r, 1/16r, MB::Sound::B4])
      expect(rows(added).last).to eq([3/8r, 1/16r, 71, 0.75])
      expect(added.events.last.value).to be_a(Integer)
      expect(rows(riff.edit(add: [1.n16, 1.n16, 72, 0.9, { accented: true }])).map { |r| r[0] }).to eq([0r, 1/16r, 1/8r, 1/4r])
      expect(rows(riff.edit(:delete, notes: [0, 2]))).to eq([[1/8r, 1/8r, 64, 1.0]])
      expect(rows(riff.edit(duplicate: 1/16r, notes: 0)).map { |r| r[0] }).to eq([0r, 1/16r, 1/8r, 1/4r])
      off_grid = MB::Sound.events([1/8r + 1/64r, 1/8r, 60, 0.75], length: 1/2r, loop: true)
      expect(off_grid.edit(quantize: 1/8r).events[0].start).to eq(1/8r)
      expect(off_grid.edit(quantize: true).events[0].start).to eq(1/8r)
      expect(rows(riff.edit(shift: 1/8r, from: 1/8r)).map { |r| r[0] }).to eq([0r, 1/4r, 3/8r])
      expect(rows(riff.edit(shift: -1/8r, from: 1/8r)).map { |r| [r[0], r[2]] }).to eq([[0r, 60], [1/8r, 67]]) # (E4's step removed)
      expect(riff.edit(shift: 1/4r).events.length).to eq(2) # (G4 leaves the clip)
    end

    it 'keeps the length, looping, seed, alignment, and controller lanes, and drops the recipe and name' do
      c = MB::Sound.events([0r, 1/4r, 48, 0.8], length: 1r, loop: true, seed: 3, align: :launch, controls: { cc1: [[0r, 0.0], [1/2r, 1.0]] }).named(:lane_clip)
      e = c.edit(move: 1/8r)
      expect([e.length, e.looping?, e.seed, e.align, e.controls.map(&:name)]).to eq([1r, true, 3, :launch, [:cc1]])
      expect(e.named?).to eq(false)
      expect(riff.edit(velocity: 0.6).to_ruby).to eq('seq(C4, !E4, G4.n4, key: :c).n8.vel(0.6).loop') # (clip-editor-2: seq where it fits)
      expect(e.to_ruby).to start_with('events(') # (controller lanes)
    end

    it 'explains wrong ops, indexes, and values' do
      expect { riff.edit(mvoe: 1/16r) }.to raise_error(ArgumentError, /did you mean move/)
      expect { riff.edit(move: 1/16r, velocity: 0.5) }.to raise_error(ArgumentError, /one op/)
      expect { riff.edit(:delete) }.to raise_error(ArgumentError, /needs notes:/)
      expect { riff.edit(move: 1/16r, notes: 3) }.to raise_error(ArgumentError, /No note 3: the clip has 3 notes \(0\.\.2\)/)
      expect { riff.edit(move: 'x') }.to raise_error(ArgumentError, /move: is whole notes/)
      expect { riff.edit(accent: 1) }.to raise_error(ArgumentError, /true or false/)
      expect { riff.edit(add: [0r, 1/8r]) }.to raise_error(ArgumentError, /add: is a row/)
      expect { riff.edit(add: [0r, 1/8r, 'C4']) }.to raise_error(ArgumentError, /Event values are numbers/)
      expect { riff.edit(add: [0r, 1/8r, 60], notes: 0) }.to raise_error(ArgumentError, /takes no notes:/)
      expect { riff.edit(move: 1/8r, from: 0r) }.to raise_error(ArgumentError, /from: goes with shift:/)
      expect { riff.edit(transpose: 0.5) }.to raise_error(ArgumentError, /semitones/)
      expect { riff.edit(:delete, notes: 'a') }.to raise_error(ArgumentError, /notes: picks notes/)
      expect { beat.edit(:delete, notes: 0) }.to raise_error(ArgumentError, /row: :bd/)
      expect { beat.edit(:delete, notes: 0, row: :sdd) }.to raise_error(ArgumentError, /did you mean :sd/)
    end
  end

  describe 'literals' do
    it 'loads back to the same events (documents and Ruby), names and all' do
      edited = riff.edit(move: -1/128r, notes: 0).edit(slide: true, notes: 1).edit(flam: 0.015, notes: 2).named(:riff_v2)
      text = edited.to_ruby
      expect(text).to include('events(', '.named(:riff_v2)')
      loaded(text).each do |back|
        expect(back.events).to eq(edited.events)
        expect([back.length, back.looping?, back.name]).to eq([edited.length, true, :riff_v2])
      end
    end

    it 'writes an edited kit as grid(row: ...), every row a literal (seq(...) where it fits, clip-editor-2)' do
      k = beat.edit(add: [3/8r, 1/16r, 38], row: :sd).edit(move: 1/512r, notes: 0, row: :bd)
      text = k.to_ruby
      expect(text).to start_with('grid(').and include('bd: events(', 'sd: seq(')
      loaded(text).each do |back|
        expect(back.rows.transform_values(&:events)).to eq(k.rows.transform_values(&:events))
      end
      expect(k.rows[:bd].events.map(&:start)).to eq([1/512r, 1/4r]) # (off a 128th grid: events)
    end

    it 'bakes a generator clip to its first cycle' do
      MB::Sound.seed(4)
      gen = MB::Sound.motifs(MB::Sound.scale(:minor, :a), 4)
      expect(edit.bakes?(gen)).to eq(true)
      first = edit.events_of(gen)
      baked = gen.edit(velocity: 0.5, notes: 0)
      expect(baked.variations).to eq([])
      expect(baked.events.map(&:start)).to eq(first.map(&:start))
      expect(baked.events.map(&:value)).to eq(first.map(&:value))
      expect(edit.bakes?(riff)).to eq(false)
    end
  end

  # The sweep: random walks of edits over seeded clips, each step checked
  # for the invariants every op keeps (clip-editor-1: one property spec
  # covering the class, so a new op is checked by adding it to the walk).
  describe 'random edit walks' do
    def random_op(rng, clip)
      n = clip.events.length
      pick = -> { n.zero? ? nil : Array.new(rng.rand(1..[n, 3].min)) { rng.rand(n) }.uniq }
      amount = -> { [1/16r, -1/16r, 1/128r, -1/128r, 1/8r, 3/16r].sample(random: rng) }
      ops = [
        -> { [{ move: amount.() }, pick.()] },
        -> { [{ lengthen: amount.() }, pick.()] },
        -> { [{ transpose: rng.rand(-3..3) }, pick.()] },
        -> { [{ velocity: rng.rand.round(2) }, pick.()] },
        -> { [{ accent: rng.rand < 0.5 }, pick.()] },
        -> { [{ slide: rng.rand < 0.5 }, pick.()] },
        -> { [{ flam: [true, false, 0.01].sample(random: rng) }, pick.()] },
        -> { [{ add: [rng.rand(8) * 1/16r, [1/16r, 1/8r].sample(random: rng), rng.rand(48..72)] }, nil] },
        -> { n.zero? ? nil : [{ delete: true }, pick.()] },
        -> { [{ duplicate: amount.().abs }, pick.()] },
        -> { [{ quantize: [1/16r, 1/8r, true].sample(random: rng) }, pick.()] },
        -> { [{ shift: amount.(), from: rng.rand(8) * 1/16r }, nil] },
      ]
      ops.sample(random: rng).() || ops[7].()
    end

    # (clip-editor-2: the literal prints as seq(...) where it fits, else
    # events(...) with note names; either loads back to the same clip and
    # prints the same text again, and both forms come up in the walk)
    it 'keeps events sorted, inside the clip, at least MIN_LENGTH long, loading back the same' do
      rng = Random.new(Integer(ENV.fetch('FUZZ_SEED', 7)))
      steps = Integer(ENV.fetch('FUZZ', 120))
      clip = riff
      forms = Hash.new(0)
      steps.times do |i|
        opts, notes = random_op(rng, clip)
        kw = opts.dup
        from = kw.delete(:from)
        args = kw.key?(:delete) ? [:delete] : []
        kw.delete(:delete)
        before = clip
        clip = clip.edit(*args, notes: notes, **(from.nil? ? {} : { from: from }), **kw)
        what = "step #{i}: #{opts.inspect} notes: #{notes.inspect} on #{before}"
        starts = clip.events.map(&:start)
        expect(starts).to eq(starts.sort), what
        expect(clip.events.map(&:start)).to all(be >= -edit::EARLY).and(all(be < 1/2r)), what
        expect(clip.events.map(&:length)).to all(be >= edit::MIN_LENGTH), what
        expect([clip.length, clip.looping?]).to eq([1/2r, true]), what
        text = clip.to_ruby
        back = MB::Sound::GraphIO.load(text)
        expect(back.events).to eq(clip.events), "#{what}\n#{text}"
        expect([back.length, back.looping?]).to eq([1/2r, true]), "#{what}\n#{text}"
        expect(back.to_ruby).to eq(text), what
        expect(text).not_to match(/\[[^\[\]]+, [^\[\]]+, \d+, /), "#{what}\n#{text}" # (note names, not numbers)
        forms[text[/\A\w+/]] += 1
        expect(clip.events.map(&:velocity)).to all(be_between(0, 1)), what
        # (every few steps a clip trimmed to one note at a time, so seq(...)
        # comes up as often as edits allow)
        if i % 5 == 4
          mono = MB::Sound::Sequence::SeqLiteral.send(:steps_of, clip)
          clip = clip.edit(:delete, notes: clip.events.each_cons(2).each_with_index.filter_map { |(a, b), j| j + 1 if b.start < a.start + a.length }) if mono.nil? && clip.events.length > 1
        end
      end
      expect(forms.keys.sort).to eq(%w[events seq]) if steps >= 60
    end
  end

  it 'plays an edited clip the same at any buffer size' do
    edited = riff.edit(move: -1/128r, notes: 0).edit(move: 1/64r, notes: 2).edit(add: [3/8r + 1/96r, 1/32r, 72]).edit(slide: true, notes: 1)
    make = -> { edited.synth(voices: 2) { |v| v.tone.sine * v.amp_env(0.001, 0.02, 0.5, 0.01) } }
    expect_invariant(make, seconds: 1.2, sizes: [[367, 368], [1]], one_sample_seconds: 0.3)
  end
end
