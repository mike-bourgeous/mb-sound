# This is the C extension from ext/mb/sound/fast_resample/
RSpec.describe(MB::Sound::FastResample, :aggregate_failures) do
  let(:converter_mode) { nil }
  let(:r_half) { MB::Sound::FastResample.new(0.5, converter_mode) { |s| Numo::SFloat.zeros(s) } }
  let(:r_double) { MB::Sound::FastResample.new(2, converter_mode) { |s| Numo::SFloat.zeros(s) } }

  it 'loads when the GC runs at every allocation' do
    # Init_fast_resample once kept its converter hashes in C statics the GC
    # didn't know about, so a GC while filling them crashed on load
    # (intermittently in normal runs, every time under GC.stress).
    so = File.expand_path('../../../../lib/mb/sound/fast_resample.so', __dir__)
    code = 'require "bundler/setup"; require "numo/narray"; GC.stress = true; require ARGV[0]; GC.stress = false; p MB::Sound::FastResample::CONVERTER_IDS.size'
    out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`

    expect($?).to be_success, out
    # Last line only: under `rake memcheck` (RUBY_FREE_AT_EXIT=1) Ruby
    # first warns "Free at exit is experimental".
    expect(out.lines.last.to_i).to be > 0, out
  end

  describe '#initialize' do
    it 'raises an error if the rate ratio is too small' do
      expect { MB::Sound::FastResample.new(257) { } }.to raise_error(ArgumentError, /ratio.*<= 256/)
      expect { MB::Sound::FastResample.new(Float::INFINITY) { } }.to raise_error(ArgumentError, /ratio.*<= 256/)
    end

    it 'raises an error if the rate ratio is too large' do
      expect { MB::Sound::FastResample.new(0.999 / 256.0) { } }.to raise_error(ArgumentError, /ratio.*>= 1.256/)
      expect { MB::Sound::FastResample.new(-1) { } }.to raise_error(ArgumentError, /ratio.*>= 1.256/)
    end

    it 'raises an error if the rate ratio is not a number' do
      expect { MB::Sound::FastResample.new(Float::NAN) { } }.to raise_error(ArgumentError, /ratio.*NaN/)
    end

    it 'raises an error if no block was given' do
      expect { MB::Sound::FastResample.new(1) }.to raise_error(/block/)
    end

    it 'succeeds when given a reasonable ratio' do
      expect { MB::Sound::FastResample.new(Math::PI) { } }.not_to raise_error
      expect { MB::Sound::FastResample.new(0.1) { } }.not_to raise_error
    end

    it 'defaults to the best sinc interpolator' do
      expect(MB::Sound::FastResample.new(1){}.mode_id).to eq(0)
    end

    context 'with a resampling mode parameter' do
      it 'falls back to best sinc if mode is nil' do
        r = MB::Sound::FastResample.new(1, nil) { }
        expect(r.mode_id).to eq(0)
      end

      it 'supports :libsamplerate_best' do
        r = MB::Sound::FastResample.new(1, :libsamplerate_best) { }
        expect(r.mode_id).to eq(0)
      end

      it 'supports :libsamplerate_fastest' do
        r = MB::Sound::FastResample.new(1, :libsamplerate_fastest) { }
        expect(r.mode_id).to eq(2)
      end

      it 'supports :libsamplerate_linear' do
        r = MB::Sound::FastResample.new(1, :libsamplerate_linear) { }
        expect(r.mode_id).to eq(4)
      end

      it 'supports :libsamplerate_zoh' do
        r = MB::Sound::FastResample.new(1, :libsamplerate_zoh) { }
        expect(r.mode_id).to eq(3)
      end

      it 'converts Strings to Symbols' do
        r = MB::Sound::FastResample.new(1, "libsamplerate_fastest") { }
        expect(r.mode_id).to eq(2)
      end

      it 'accepts libsamplerate integer IDs' do
        r = MB::Sound::FastResample.new(1, 1) { }
        expect(r.mode_id).to eq(1)
        expect(r.mode_name).to eq(:"Medium Sinc Interpolator")
      end

      it 'raises an error for an unsupported name' do
        expect { MB::Sound::FastResample.new(0.5, :invalid_name_forever) { } }.to raise_error(/Unsupported.*invalid_name/)
      end

      it 'raises an error for an unsupported integer' do
        expect { MB::Sound::FastResample.new(0.5, -367) { } }.to raise_error(/Unsupported.*-367/)
      end

      MB::Sound::FastResample::CONVERTER_IDS.each do |name, id|
        it "supports #{name.inspect}" do
          r = MB::Sound::FastResample.new(1, name) { }
          expect(r.mode_id).to eq(id)
        end
      end
    end
  end

  describe '#read' do
    it 'reads steady buffer sizes without allocating' do
      data = Numo::SFloat.ones(64)
      r = MB::Sound::FastResample.new(1.5, :libsamplerate_fastest) { |size| data.length == size ? data : (data = Numo::SFloat.ones(size)) }
      first = nil
      10.times { first = r.read(128) }
      same = true
      before = GC.stat(:total_allocated_objects)
      100.times { same &&= r.read(128).equal?(first) }
      # Reads used to allocate a Range, a view, and an Array per call
      expect((GC.stat(:total_allocated_objects) - before) / 100.0).to be < 0.1
      expect(same).to eq(true)

      # A shorter read than the buffer is a view, kept while the size holds
      short = r.read(100)
      expect(short.length).to eq(100)
      expect(r.read(100)).to equal(short)
    end

    # fixes-25: libsamplerate keeps the callback data pointer it was given at
    # creation, which was the resampler's own VALUE; after GC.compact moved
    # the resampler, its next read raised "Callback is NilClass, not a Proc"
    # (the old slot's ivars).  It now gets a malloc'd struct that GC updates.
    # (In a child process: a stale pointer may also crash.)
    it 'reads on after GC.compact moves the resampler' do
      so = File.expand_path('../../../../lib/mb/sound/fast_resample.so', __dir__)
      code = <<~'RUBY'
        require "bundler/setup"; require "numo/narray"; require "objspace"; require "json"; require ARGV[0]
        make = -> { pos = 0; MB::Sound::FastResample.new(0.75, :libsamplerate_fastest) { |n| x = Numo::SFloat.new(n).seq(pos) * 1e-3; pos += n; x } }
        ref = make.()
        want = Array.new(12) { ref.read(100).dup }
        r = make.()
        got = Array.new(6) { r.read(100).dup }
        before = JSON.parse(ObjectSpace.dump(r))["address"]
        GC.verify_compaction_references(expand_heap: true, toward: :empty)
        moved = JSON.parse(ObjectSpace.dump(r))["address"] != before
        6.times { got << r.read(100).dup }
        puts "moved=#{moved} same=#{got == want}"
      RUBY
      out = `ruby -e #{code.shellescape} #{so.shellescape} 2>&1`
      expect($?).to be_success, out
      expect(out.lines.last).to eq("moved=true same=true\n"), out
    end

    # (batch 22's memcheck, fix-batch22: libsamplerate's linear converter
    # read the frame before a one-frame block, an invalid read from
    # Resample.lookahead's one-frame feeding, and kept a pointer into the
    # block's buffer for the next read; FastResample now hands it a copy
    # after the previous block's last frame)
    describe 'blocks given to libsamplerate' do
      let(:data) { rng = Random.new(1108); Numo::SFloat.cast(Array.new(2000) { rng.rand * 2 - 1 }) }

      # Output of +mode+ at +ratio+, fed +chunk+ frames per callback from
      # +buf+ (a buffer the callback refills; +scribble+ overwrites it
      # after every read), read 5 frames at a time.
      def run(mode, ratio, chunk, scribble: false)
        buf = Numo::SFloat.zeros(chunk)
        pos = 0
        fr = MB::Sound::FastResample.new(ratio, mode) { |_|
          next nil if pos >= data.length
          n = MB::M.min(chunk, data.length - pos)
          buf = Numo::SFloat.zeros(n) if buf.length != n
          buf[0...n] = data[pos...(pos + n)]
          pos += n
          buf
        }
        out = []
        300.times do
          x = fr.read(5) or break
          out << x.dup
          buf.fill(7) if scribble
        end
        SpecBuffers.join(out)
      end

      MB::Sound::GraphNode::Resample::MODES.grep(/libsamplerate/).each do |mode|
        it "#{mode}: gives the same output fed one frame per callback as in big blocks" do
          [2.0, 0.5, 0.919].each do |ratio|
            one = run(mode, ratio, 1)
            big = run(mode, ratio, 1000)
            # (the zero-order hold gives a frame more at the end of the
            # stream fed one frame at a time)
            n = MB::M.min(one.length, big.length)
            expect(n).to be >= big.length - 1
            expect(one[0...n]).to eq(big[0...n]), "#{mode} at #{ratio}"
          end
        end

        it "#{mode}: copies each block (a callback's buffer changed after a read changes nothing)" do
          expect(run(mode, 0.919, 1000, scribble: true)).to eq(run(mode, 0.919, 1000))
        end
      end
    end

    shared_examples_for 'a working libsamplerate wrapper' do
      it 'can read zeros' do
        result = r_half.read(100)
        expect(result.length).to eq(100)
        expect(result.abs.max).to eq(0)
      end

      it 'can read ones' do
        # TODO: Better way of changing the callback for tests
        r_half.instance_variable_set(:@callback, ->(size) { Numo::SFloat.ones(size) })

        result = r_half.read(100)
        expect(result.length).to eq(100)
        expect((result - 1).abs.max).to be_between(0, 0.5)
        expect(result.sum / result.length - 1).to be_between(-1e-2, 1e-2)
      end

      it 'raises an error if given something other than Numo::SFloat' do
        # TODO: Better way of changing the callback for tests
        r_half.instance_variable_set(:@callback, ->(size) { Numo::DFloat.ones(size) })

        expect { r_half.read(100) }.to raise_error(TypeError, /SFloat/)
      end

      it 'can handle a subset view from the read block' do
        # TODO: Better way of changing the callback for tests
        r_double.instance_variable_set(:@callback, ->(size) { Numo::SFloat.zeros(size).concatenate(Numo::SFloat.ones(size))[0...size] })

        result = r_double.read(100)
        expect(result.length).to eq(100)
        10.times do
          expect(result.abs.max).to eq(0) # Never reaches the ones after the end
        end
      end

      it 'can grow the internal buffer' do
        result = r_half.read(10)
        expect(result.length).to eq(10)

        result = r_half.read(100000)
        expect(result.length).to eq(100000)

        result = r_half.read(10)
        expect(result.length).to eq(10)
      end

      pending 'handles short read'
      pending 'handles zero size at end of stream'
      pending 'handles nil at end of stream'
    end

    MB::Sound::FastResample::CONVERTER_IDS.each do |name, id|
      context "when mode is #{name.inspect} (ID=#{id})" do
        let(:converter_mode) { name }

        it 'has the correct mode' do
          expect(r_half.mode_id).to eq(id)
          expect(r_double.mode_id).to eq(id)
        end

        it_behaves_like 'a working libsamplerate wrapper'
      end
    end

    context 'with the ZOH interpolator' do
      it 'duplicates values as expected based on ratio' do
        data = Numo::SFloat[1, 2, 3, -4, -5]
        arrinput = MB::Sound::ArrayInput.new(data: data)
        r = MB::Sound::FastResample.new(4, :libsamplerate_zoh, &arrinput.method(:sample))
        expect(r.read(1)).to eq(Numo::SFloat[1])
        expect(r.read(3)).to eq(Numo::SFloat.ones(3));

        # libsamplerate has some lag so skip the extra copies of the first element
        d = nil
        loop do
          d = r.read(1)
          break if d[0] != 1
        end
        expect(d).to eq(Numo::SFloat[2])

        expect(r.read(6)).to eq(Numo::SFloat[2, 2, 2, 3, 3, 3])
      end
    end
  end
end
