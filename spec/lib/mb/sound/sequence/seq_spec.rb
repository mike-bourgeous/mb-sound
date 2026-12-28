RSpec.describe(MB::Sound::Sequence::Seq) do
  def times(clip)
    clip.events.map { |e| [e.value, e.start, e.length] }
  end

  # ux-fix-1 item 4: chord steps (an Array or a Generative::Chord)
  describe 'chord steps' do
    it 'stacks an Array or a chord value in one step, taking the length methods' do
      c = MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3], MB::Sound::Tie, MB::Sound.chord(:min7, root: :d), nil, MB::Sound::E4).n4
      rows = c.events.map { |e| [e.start, e.length, e.value] }
      expect(rows).to eq([
        [0r, 1/2r, MB::Sound::C3.number], [0r, 1/2r, MB::Sound::E3.number], [0r, 1/2r, MB::Sound::G3.number],
        *[MB::Sound::D4, MB::Sound::F4, MB::Sound::A4, MB::Sound::C5].map { |n| [1/2r, 1/4r, n.number] },
        [1r, 1/4r, MB::Sound::E4.number],
      ])
      expect(c.length).to eq(5/4r)
    end

    it 'moves every note of a chord with transpose and octave marks' do
      expect(MB::Sound.seq([MB::Sound::C3, MB::Sound::E3]).transpose(2).events.map(&:value)).to eq([MB::Sound::D3.number, MB::Sound::Gb3.number])
      expect(MB::Sound.seq([MB::Sound::C3, MB::Sound::E3]).up.events.map(&:value)).to eq([MB::Sound::C4.number, MB::Sound::E4.number])
    end

    it 'prints back as written and names the chord form in errors' do
      expect(MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3]).n8.to_ruby).to eq('seq([C3, E3, G3], key: :c).n8')
      expect { MB::Sound.seq(:foo) }.to raise_error(ArgumentError, /an Array of notes for a chord \(\[C3, E3, G3\]\)/)
      expect { MB::Sound.seq([]) }.to raise_error(ArgumentError, /at least one note/)
    end
  end

  describe 'note length methods' do
    it 'sets the length of a single note' do
      expect(times(MB::Sound::C4.n8)).to eq([[60, 0, 1/8r]])
      expect(times(MB::Sound::C4.n6)).to eq([[60, 0, 1/6r]])
      expect(times(MB::Sound::C4.n(5))).to eq([[60, 0, 1/5r]])
      expect(times(MB::Sound::C4.len(3/16r))).to eq([[60, 0, 3/16r]])
      expect(times(MB::Sound::C4.beats(1.5))).to eq([[60, 0, 3/8r]])
    end

    it 'defines n1 through n8 and larger common divisions' do
      [1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 24, 32, 64, 128].each do |k|
        expect(MB::Sound::C4.public_send("n#{k}").length).to eq(Rational(1, k))
      end
    end

    it 'has long names' do
      expect(MB::Sound::C4.whole.length).to eq(1)
      expect(MB::Sound::C4.half.length).to eq(1/2r)
      expect(MB::Sound::C4.quarter.length).to eq(1/4r)
      expect(MB::Sound::C4.eighth.length).to eq(1/8r)
      expect(MB::Sound::C4.sixteenth.length).to eq(1/16r)
      expect(MB::Sound::C4.thirty_second.length).to eq(1/32r)
    end

    it 'supports dotted, double-dotted, and triplet modifiers' do
      expect(MB::Sound::C4.n4.d.length).to eq(3/8r)
      expect(MB::Sound::C4.n4.dotted.length).to eq(3/8r)
      expect(MB::Sound::C4.n4.dd.length).to eq(7/16r)
      expect(MB::Sound::C4.n4.t.length).to eq(MB::Sound::C4.n6.length)
      expect(MB::Sound::C4.quarter.triplet.length).to eq(1/6r)
    end

    it 'defaults a Note without a length to a quarter note' do
      expect(MB::Sound.seq(MB::Sound::C4).length).to eq(1/4r)
    end
  end

  describe 'default lengths' do
    it 'sets only the steps without a length' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4.n4).n8
      expect(times(s)).to eq([[60, 0, 1/8r], [64, 1/8r, 1/8r], [67, 1/4r, 1/4r]])
      expect(s.length).to eq(1/2r)
    end

    it 'applies to rests' do
      s = MB::Sound.seq(MB::Sound::C4, nil, MB::Sound.rest, MB::Sound::E4).n16
      expect(times(s)).to eq([[60, 0, 1/16r], [64, 3/16r, 1/16r]])
    end

    it 'keeps unset lengths through transpose and vel' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).transpose(12).vel(0.5).n8
      expect(times(s)).to eq([[72, 0, 1/8r], [76, 1/8r, 1/8r]])
      expect(s.events.map(&:velocity)).to eq([0.5, 0.5])
    end

    it 'resolves unset steps to quarter notes when stretched' do
      expect(MB::Sound.seq(MB::Sound::C4, MB::Sound::E4.n8).d.length).to eq(9/16r)
    end
  end

  describe '#repeat' do
    it 'repeats the steps and keeps unset lengths settable' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).repeat(3).n8
      expect(s).to be_a(described_class)
      expect(s.events.map(&:value)).to eq([60, 64] * 3)
      expect(s.length).to eq(3/4r)
    end

    it 'is aliased to *' do
      expect((MB::Sound.seq(MB::Sound::C4) * 2).n16.length).to eq(1/8r)
    end

    it 'rejects non-positive counts' do
      expect { MB::Sound.seq(MB::Sound::C4).repeat(0) }.to raise_error(ArgumentError)
    end
  end

  describe '#legato' do
    it 'shortens notes without changing the rhythm, keeping unset lengths settable' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).legato(0.75).n8
      expect(s.events.map { |e| [e.value, e.start, e.sounds] }).to eq([[60, 0, 3/32r], [64, 1/8r, 3/32r]])
      expect(s.length).to eq(1/4r)
    end

    it 'converts float fractions to exact Rationals' do
      expect(MB::Sound::C4.n4.legato(0.85).events[0].sounds).to eq(17/80r)
    end

    it 'can make notes overlap' do
      expect(MB::Sound::C4.n8.legato(2).events[0].sounds).to eq(1/4r)
    end

    it 'has a staccato shortcut' do
      expect(MB::Sound::C4.n4.staccato.events[0].sounds).to eq(1/8r)
    end

    it 'works on combined clips and grid kits' do
      c = (MB::Sound::C4.n4 | MB::Sound::E4.n4).legato(0.5)
      expect(c.events.map(&:sounds)).to eq([1/8r, 1/8r])
      kit = MB::Sound.grid(8, kick: 'xx').legato(0.5)
      expect(kit[:kick].events.map(&:sounds)).to eq([1/16r, 1/16r])
    end

    it 'is 0.99 for notes that say nothing, and the last one said wins, whatever comes between' do
      line = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8
      expect(line.events.map(&:sounds)).to eq([99/800r] * 2)
      expect(line.legato(0.5).legato(1).events.map(&:sounds)).to eq([1/8r] * 2)
      expect((line | line).legato(0.5).legato(1).events.map(&:sounds)).to eq([1/8r] * 4)
      # (whole steps for what comes after: a second hit on its half)
      expect(line.legato(0.5).ratchet(2).events.map { |e| [e.start, e.sounds] }).to eq((0..3).map { |i| [i / 16r, 1/32r] })
      expect(line.ratchet(2).events.map(&:start)).to eq((0..3).map { |i| i / 16r })
      expect(line.swing(2/3r, 8).events.map { |e| [e.start, e.end_time] }).to eq([[0, 1/6r], [1/6r, 1/4r]])
      # (a length, as given; a listed one too)
      expect(line.legato(1.n32).events.map(&:sounds)).to eq([1/32r] * 2)
      expect(MB::Sound.events([0r, 1/8r, 60, 0.75], [1/8r, 1/8r, 64, 0.75, { legato: 1/2r }]).events.map(&:sounds)).to eq([1/8r, 1/16r])
    end

    it 'rejects invalid fractions' do
      expect { MB::Sound::C4.n4.legato(0) }.to raise_error(ArgumentError, /Legato/)
    end
  end

  it 'plays nested clips in place' do
    s = MB::Sound.seq(MB::Sound::C4.n8, MB::Sound.seq(MB::Sound::E4, MB::Sound::G4).n16, MB::Sound::C5.n8)
    expect(times(s)).to eq([[60, 0, 1/8r], [64, 1/8r, 1/16r], [67, 3/16r, 1/16r], [72, 1/4r, 1/8r]])
  end

  it 'accepts numbers as values' do
    expect(MB::Sound.seq(400, 800).n8.events.map(&:value)).to eq([400, 800])
  end

  it 'rejects unsupported items' do
    expect { MB::Sound.seq('C4') }.to raise_error(ArgumentError, /Cannot sequence/)
  end

  it 'can be displayed' do
    expect(MB::Sound.seq(MB::Sound::C4, nil).n8.inspect).to eq('#<Seq(n4: C4@0+n8)>')
  end

  describe '#reverse and #permute' do
    let(:c4) { MB::Sound::C4 }
    let(:e4) { MB::Sound::E4 }
    let(:g4) { MB::Sound::G4 }

    it 'reverses steps, keeping unset lengths settable' do
      s = MB::Sound.seq(c4, e4.n4, nil, g4).reverse
      expect(s).to be_a(MB::Sound::Sequence::Seq)
      expect(s.n8.events.map { |e| [e.value, e.start, e.length] }).to eq([[67, 0, 1/8r], [64, 1/4r, 1/4r], [60, 1/2r, 1/8r]])
      expect(MB::Sound.seq(c4, e4).retrograde.n8.events.map(&:value)).to eq([64, 60])
    end

    it 'reverses nested clips' do
      s = MB::Sound.seq(c4, MB::Sound.seq(e4, g4).n16).n8.reverse
      expect(s.events.map(&:value)).to eq([67, 64, 60])
    end

    it 'permutes notes among note steps, keeping rests, lengths, and settable lengths' do
      s = MB::Sound.seq(c4, nil, e4.n4, g4).permute([2, 0, 1])
      expect(s).to be_a(MB::Sound::Sequence::Seq)
      expect(s.n8.events.map { |e| [e.value, e.start, e.length] }).to eq([[67, 0, 1/8r], [60, 1/4r, 1/4r], [64, 1/2r, 1/8r]])
      expect(MB::Sound.seq(c4, e4, g4).shuffle(seed: 2).events.map(&:value).sort).to eq([60, 64, 67])
      expect { MB::Sound.seq(c4, e4).permute([0]) }.to raise_error(ArgumentError, /indices 0 to 1/)
    end

    it 'remembers the source' do
      s = MB::Sound.seq(c4, e4).n8
      expect(s.reverse.source).to equal(s)
      expect(s.permute.source).to equal(s)
    end
  end
end
