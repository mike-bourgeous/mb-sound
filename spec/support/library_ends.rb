require_relative 'setting_ends'

# Library instruments and kits with a setting at 0 (or an end of its range):
# the number in a script against the track's knob (see SettingEnds; clean_808
# and jungle_808 were 44 dB down on every track, live knobs M5).
module LibraryEnds
  QUICK = %i[clean_808 jungle_808 house_bass bowl impact tr909].freeze
  RIFF = -> { MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop }
  CONGAS = -> { MB::Sound.grid(16, low_conga: 'x...x...', mid_conga: '..x...x.', maracas: 'x.x.').loop }
  DRUMS = -> { MB::Sound.grid(16, kick: 'x...x...', snare: '....x...', closed_hat: 'x.x.x.x.').loop }

  # Knobs read as the kit builds, with the dB they may differ by: a turn
  # builds it again for the next bar, with its noise drawn anew.
  REBUILT = { tune: 0.5 }.freeze

  # Voices that a grid knows by another name (their GM note's).
  ROWS = { steel_snare: :electric_snare }.freeze

  # Kits whose tune is left out, with why.
  OPEN = {}.freeze

  # Every shipped instrument and kit but the SQ-80's (they stay out of
  # sweeps for now).
  def self.entries
    MB::Sound::Library.index.entries.select { |e| %i[instrument kit].include?(e.kind) && e.shelf.shipped? && e.builder }
      .reject { |e| e.family == :sq80 || e.name.to_s.start_with?('sq80') }.uniq(&:name)
  end

  # What +e+ plays: notes, or each voice of a kit in turn (the drums most
  # have, for a document that is a kit).
  def self.riff(e)
    voices = e.params.keys.map(&:to_s).grep(/\//).map { |k| k.split('/')[0].to_sym }.uniq if e.kind == :kit
    return DRUMS.call if e.kind == :kit && voices.empty? || %i[clack_kit funk_kit dnb_drums].include?(e.name)
    return CONGAS.call if %i[funk_perc jungle_perc].include?(e.name)
    return RIFF.call unless voices
    MB::Sound.grid(16, **voices.each_with_index.to_h { |v, i| [ROWS.fetch(v, v), Array.new(16) { |j| (j + i) % 8 == 0 ? 'x' : '.' }.join] }).loop
  end

  # { param => its ends } of +e+'s panel: 0 where its range holds it, and
  # with +all+ the range's ends.
  def self.panel(e, all: false)
    (MB::Sound::Arrangement::TrackKnobs.entry_params(e) || e.params.keys).filter_map { |n|
      p = e.params[n]
      next unless p&.range.is_a?(Range) && p.bounded?
      lo, hi = [p.range.begin, p.range.end].map { |v| MB::Sound::Param.magnitude(v).to_f }
      ends = [*(0.0 if lo <= 0 && hi >= 0), *([lo, hi] if all)].uniq
      [n, ends] unless ends.empty?
    }.to_h
  end

  # +e+ as a script plays it: its settings (+given+ among them) numbers.
  def self.script(e, given = {})
    given.each { |n, v| e = e.with(**n.to_s.split('/').reverse.reduce(v) { |h, k| { k.to_sym => h } }) }
    ->(c) { MB::Sound::Session.with_context_fields(patch_track: nil) { e.call(c) } }
  end

  def self.play(code, e, cells:, turn: nil, wait: 1)
    steps = [[SettingStates::LOOP * wait, turn && ->(s) { s.turn(turn[0], turn[1], smooth: 0) }], SettingEnds::STEPS[1]]
    SettingStates.play(code, steps, cells: cells, riff: riff(e))[0][1]
  end

  # How many dB the track's knob at +to+ is from the number (nil: param n
  # as the entry has it).
  def self.panel_db(e, n = nil, to = nil)
    wait = REBUILT.key?(n) ? 8 : 1 # (loops of a quarter note)
    number = play(script(e, n ? { n => to } : {}), e, cells: false, wait: wait)
    knob = play(e, e, cells: true, wait: wait, turn: n && [MB::Sound::Session::Name.param(:x, n), to])
    SettingEnds.level(knob) - SettingEnds.level(number)
  end

  # { path => knob } of the settings of the builders inside +e+ (an echo's
  # feedback, a room's decay) that +e+'s panel doesn't turn.
  def self.inside(e)
    _, c = SettingStates.play(->(clip) { e.call(clip) }, [[1, nil]], riff: riff(e))
    c.entries.filter_map { |path, x|
      k = x.knob
      next unless k&.cell && k.cell.kind != :panel && !k.spec.choices? && k.spec.range.cover?(0.0) && k.cell.written != 0
      next if k.spec.param&.type == :duration # (a tempo length turns to lengths)
      [path.to_s, k] if x.nodes.any? { |n, _| n.is_a?(MB::Sound::GraphNode::BuilderSection) || n.is_a?(MB::Sound::GraphNode::BuilderSection::Setting) }
    }.to_h
  end

  # As #panel_db for builder setting +path+ (knob +k+) at 0; nil where the
  # printer has no place for it or the code refuses 0.
  def self.inside_db(e, path, k)
    code = ->(clip) { e.call(clip) }
    lit = SettingEnds.written(code, path, k, 0.0, riff: riff(e)) or return nil
    number = begin
      play(lit, e, cells: false)
    rescue MB::Sound::Arrangement::PatchCheck::PatchError
      return nil
    end
    [play(lit, e, cells: true), play(code, e, cells: true, turn: [:"x/#{path}", 0])].map { |x| SettingEnds.level(x) - SettingEnds.level(number) }.max_by(&:abs)
  end
end

RSpec.shared_examples 'library settings at their ends' do |part, of|
  after { MB::Sound.rewind }

  # (those that were wrong once in every suite, and a sample: SweepSample)
  list = LibraryEnds.entries.each_with_index.filter_map { |e, i| e if i % of == part }
  SweepSample.rows(list, daily: 0, full: 2) do |e, i, tier|
    tier = { swept: true } if LibraryEnds::QUICK.include?(e.name)
    it "#{e.head_path}", :aggregate_failures, **tier, render_budget: { seconds: 900, reason: 'each setting of an instrument at its ends, as a number and as a knob' } do
      whole = SweepSample::WHOLE
      expect(LibraryEnds.panel_db(e).abs).to be <= 0.1, "#{e.name} on a track isn't as loud as in a script"
      panel = LibraryEnds.panel(e, all: whole).flat_map { |n, ends| ends.map { |v| [n, v] } }
      panel = SweepSample.take(panel, 3, i)
      panel.each do |n, v|
        next if n == :tune && LibraryEnds::OPEN.key?(e.name)
        next if n == :cutoff && v == 0.0 && e.family == :bass808 # (SettingEnds::APART, bass808/cutoff)
        db = LibraryEnds.panel_db(e, n, v)
        expect(db.abs).to be <= LibraryEnds::REBUILT.fetch(n, 0.1), "#{n} #{v}: the track's knob is #{db.round(2)} dB from the number"
      end
      next unless SPEC_SLOW || whole
      SweepSample.take(LibraryEnds.inside(e).to_a, 3, i).each do |path, k|
        db = LibraryEnds.inside_db(e, path, k) or next
        _, most = SettingEnds.noted(SettingEnds::APART, path, 0.0)
        expect(db.abs).to be <= (most || 0.1), "#{path} 0: the track's knob is #{db.round(2)} dB from the number"
      end
    end
  end
end
