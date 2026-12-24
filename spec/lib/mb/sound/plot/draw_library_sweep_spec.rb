# A drawing is a picture: it freezes nothing that plays.  A graph
# document's Strings lead through its file context (GraphIO::FileGuard) to
# the document's graph and the session's transport, and the drawing froze
# all of it (draw-freeze-1: `L.inst.init.(seq(A1).n1).draw`, then `bpm 100`
# raised FrozenError).
#
# The quick tier draws an instrument whose document names its nodes, one
# that doesn't, and a kit; the slow tier (SLOW=1) every shipped instrument
# and kit.
RSpec.describe('Drawing library sounds freezes nothing live') do
  draw_quick = %i[init acid tr909].freeze
  entries = (MB::Sound::L.inst.names + MB::Sound::L.kit.names).uniq
  draw_riff = MB::Sound.seq(MB::Sound::A1).n1
  draw_kick = MB::Sound.grid(4, kick: 'x...')
  draw_rim = MB::Sound.grid(4, rimshot: 'x...')

  after { MB::Sound.rewind }

  # What can freeze and be missed: the graph's nodes, and the transport.
  def live_parts(node)
    node.graph.reject { |n| n.is_a?(Numeric) || n.frozen? } << MB::Sound::Sequence.transport
  end

  [draw_quick, *SlowTier.slow_tier([draw_quick] + (entries - draw_quick).each_slice(12).to_a).drop(1)].each do |names|
    it "draws and snapshots #{names.join(', ')}" do
      names.each do |name|
        entry = MB::Sound::L.inst.names.include?(name) ? MB::Sound::L.inst[name] : MB::Sound::L.kit[name]
        node = begin
          entry.(name == :funk_perc ? draw_rim : draw_riff) # (a kit without a kick)
        rescue MB::Sound::GraphIO::LoadError, MB::Sound::SourceMismatch # (a kit plays its own voices only)
          entry.(draw_kick)
        end
        live = live_parts(node)
        expect(live.length).to be > 1, name.to_s

        expect(node.draw.boxes).not_to be_empty, name.to_s
        # The wiring map of every sound fits his screen, whole or without
        # its modulators, never fallen back to one box or to no waves
        view = node.draw(waves: true)
        expect(view).to be_a(MB::Sound::Plot::Wiring::View), "#{name}: #{view.note if view.respond_to?(:note)}"
        map = MB::Sound::Plot::Wiring::Map.draw(view.snapshot, 236, 63, less: true)
        expect(map).not_to be_nil, "#{name}: its map doesn't fit 236x63"
        blank = view.snapshot.parts.reject { |p| p.wave || %w[silence phasor].include?(p.name) }.map(&:title) # (a phasor resets another tone inside its kernel)
        expect(blank).to eq([]), "#{name}: boxes with no wave: #{blank.join(', ')}"
        node.graph.each do |n|
          next unless n.respond_to?(:param_snapshot)
          expect(Ractor.shareable?(n.param_snapshot)).to eq(true), "#{name}: the snapshot of #{n.class} reaches live objects"
        end
        expect(live.select(&:frozen?).map(&:class)).to eq([]), "#{name}: frozen by its drawing"
        expect { MB::Sound.bpm(MB::Sound.bpm) }.not_to raise_error, name.to_s
      end
    end
  end

  it 'leaves the tempo free to change' do
    MB::Sound::L.inst.init.(draw_riff).draw
    before = MB::Sound.bpm
    begin
      expect { MB::Sound.bpm(100) }.not_to raise_error
      expect(MB::Sound.bpm.to_f).to eq(100)
    ensure
      MB::Sound.bpm(before)
    end
  end
end
