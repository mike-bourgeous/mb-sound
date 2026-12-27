require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/sweep_sample'

# Every library sound that plays notes, on a track, in the wiring pane and in
# the RENDER pane: a picture, or words that say why there is no copy to
# draw from.  "This broke the wiring view", with an organ whose attack of 0 s
# its copy refused (2026-12-26).
RSpec.describe('Every library sound in the design panes', :aggregate_failures) do
  # Why some have no voice to copy: the sound isn't one synth's voices, or
  # these are built from nodes the instrument made before its first voice.
  WHY_NOT = /has no synth voice to copy|reads nodes made outside it/

  sounds = MB::Sound::Library.index.entries.select { |e| %i[instrument kit].include?(e.kind) && e.shelf&.name.to_s == 'builtin' }

  def session_for(entry)
    @session = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2), realtime: false, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    clips = [MB::Sound.seq(MB::Sound::A2).n4.loop, MB::Sound.seq(*(35..81).to_a).n16.loop]
    clips = [MB::Sound.grid(16, kick: 'x...x...')] if entry.kind == :kit
    MB::Sound::Session.with_context(session: @session) do
      MB::Sound.track(:t, entry)
      clips.each do |c|
        break MB::Sound.bg(:t, c)
      rescue MB::Sound::SourceMismatch, MB::Sound::GraphIO::LoadError
        next # (a kit saved as an instrument: a beat plays it)
      end
    end
    4.times { @session.process_buffer }
    @session
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    @session&.close
    MB::Sound.rewind
  end

  # A row whose setting something moves turns its base (Inspect::Bases), and
  # so does the control in its column.
  def expect_bases(info)
    info.nodes.each do |n|
      n.bases.each do |name, knobs|
        next unless knobs.length == 1 && (at = n.columns[name])
        there = info.slots.places(knobs[0]).map { |_, page, column| [page + 1, column] }
        expect(there).to include(at), "#{n.label} #{name}: the row turns #{knobs[0]} (at #{there}), its column #{at} another"
      end
    end
  end

  it 'has the library to go through' do
    expect(sounds.length).to be > 100
  end

  SweepSample.rows(sounds, daily: 3, full: 20) do |entry, _, tier|
    it "#{entry.kind} #{entry.name}", **tier do
      s = session_for(entry)
      MB::Sound::UI::Inspect.target = { track: :t, node: nil }
      slow = MB::Sound::UI::Poll.new(s).call([:inspect, :render]).first
      expect_bases(slow.inspector)
      source = slow.render_source
      next expect(source.note).to match(WHY_NOT) if source.synth.nil?

      pr = MB::Sound::UI::PatchRender
      job = pr::Job.new(seq: 1, key: [:t], source: source, input: pr.input(source, 0.5), knobs: s.knobs.map { |n, k| [n, k.value, k.spec] }, seconds: 0.5)
      wiring = MB::Sound::UI::WiringRender.render(job)
      render = pr.render(job)
      expect(wiring.error.to_s).to eq('').or match(WHY_NOT)
      expect(render.error.to_s).to eq('').or match(WHY_NOT)
      expect(wiring.snapshot.parts).not_to be_empty if wiring.error.nil?
    end
  end
end
