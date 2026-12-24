require_relative '../../../../support/surface_side'

# Ring styles that follow the params (surface-ring-styles-1): the mapper's
# kinds, the setting, and what goes to the profile, on a virtual clock with
# a stand-in session and a profile that records its partial uploads.
RSpec.describe(MB::Sound::Surface::Restyler) do
  # A B-Control profile whose partial uploads are recorded, not sent.
  class RingSpecProfile < MB::Sound::BControl::Profile
    attr_reader :chains
    attr_accessor :answer, :during

    def initialize(known: true)
      super()
      @chains = []
      @answer = 'sysex: sent 8 messages, every one acknowledged'
      @during = nil
      @unit_rings = known ? base_rings : {}
    end

    def send_rings(_link, changes)
      @during&.call
      @chains << changes.transform_values { |st, v| [st, v.round(3)] }
      @partial_uploads += 1
      changes.each { |n, (st, _)| @unit_rings[n] = st } if @answer.start_with?('sysex: sent')
      @answer
    end
  end

  StubLink = Struct.new(:profile, :model, :feedback)
  StubFeedback = Struct.new(:busy) do
    def pending? = busy
  end

  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:profile) { RingSpecProfile.new }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clock) }
  let(:link) { StubLink.new(profile, model, StubFeedback.new(false)) }
  let(:said) { [] }
  let(:setting) { :design }
  let(:restyler) { described_class.new(link, setting: setting, out: ->(t) { said << t }, clock: clock, thread: false) }
  let(:side) { TracksMapperSpec::Side.new }
  let(:table) { {} }
  let(:mapper) do
    r = restyler
    MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: clock,
                                   rings_out: ->(k, why, aligned) { r.want(k, why, aligned) }, ring_table: -> { table })
  end

  def at(t)
    now[0] = t
    model.tick(t)
    mapper.tick(t)
  end

  before do
    side.ring_kinds.merge!(:"bass/p2" => :pan, :"bass/p3" => :level, :"bass/p4" => :highpass)
  end

  it 'restyles on DESIGN page changes and focus changes: one chain of the encoders whose style changes, each at its value' do
    mapper
    expect(profile.chains).to eq([]) # (SOURCE: one generic param, as the base preset)

    side.positions[:"bass/p3"] = 0.25
    mapper.page = 1 # (FILTER: p1-p8, column 8 a param like the others)
    expect(profile.chains).to eq([{ 2 => ['pan', 0.5], 3 => ['bar', 0.25], 4 => ['cut', 0.5], 8 => ['12dot', 0.5] }])
    expect(profile.unit_rings).to include(2 => 'pan', 3 => 'bar', 4 => 'cut', 1 => '12dot', 8 => '12dot')
    expect(profile.partial_uploads).to eq(1)

    seen = []
    profile.during = -> { seen << restyler.waiting? }
    mapper.page = 2
    expect(seen).to eq([true]) # (a chain in flight still counts as waiting: a caller waiting for the styles waits for it)
    mapper.page = 1
    profile.during = nil
    profile.chains.pop(2)

    mapper.page = 1 # (the same page again: the styles are there already)
    expect(profile.chains.length).to eq(1)

    mapper.focus = :perform # (a focus change: its encoders' kinds across its pages: macros, a send, pan differ)
    expect(profile.chains.last).to eq({ 2 => ['12dot', 0.5], 3 => ['12dot', 0.5], 4 => ['12dot', 0.5], 8 => ['bar', 0.0] }) # (8: the master's level again)
    expect(restyler.kinds[1]).to eq(%i[generic pages_differ])

    mapper.page = 3 # (PERFORM's pan page: encoders only, the faders stay)
    expect(profile.chains.length).to eq(2)
    expect(restyler.status).to eq('rings: :design (on DESIGN page changes (the faders move then anyway) and on focus changes); ' \
                                  '4 partial uploads (each engages the motors)') # (two of them the in-flight check's)

    mapper.focus = :mix # (MIX starts on its pan page, but its pages differ: generic, never the pan page's style)
    expect(profile.chains.length).to eq(2)
    expect(restyler.kinds[1]).to eq(%i[generic pages_differ])
  end

  # (the maintainer, 2026-12-13: "Try to assign encoders such that they
  # don't have to change styles across pages; otherwise generic")
  context 'in a track focus whose pages agree' do
    let(:mapper) do
      r = restyler
      focuses = MB::Sound::Surface::Mappings.parse(<<~RUBY) + MB::Sound::Surface::Mappings.defaults
        focus :levels, kind: :tracks do
          encoders :send_a
          encoders :key
          encoders :pan
        end
      RUBY
      MB::Sound::Surface::Mapper.new(model, side, focuses: focuses, track: :bass, worker: false, clock: clock,
                                     rings_out: ->(k, why, aligned) { r.want(k, why, aligned) }, ring_table: -> { table })
    end

    before do
      side.ring_kinds.merge!(side.tracks.to_h { |t| [:"#{t}>verb", :level] }).merge!(side.tracks.to_h { |t| [:"#{t}/key", :level] })
    end

    it 'gives an encoder the kind all its pages agree on once, on entering the focus; generic where they differ' do
      mapper
      expect(restyler.kinds[1]).to eq(%i[generic pages_differ]) # (pan on page 3)
      table.merge!(side.tracks.to_h { |t| [t, { pan: :level }] }) # (a set that wants a bar on its pans too)
      mapper.focus = :mix
      mapper.focus = :levels
      expect(restyler.kinds[1]).to eq(%i[level param])
      expect(profile.chains.last.values.map(&:first).uniq).to eq(['bar'])
      n = profile.chains.length
      mapper.page = 1
      mapper.page = 2
      expect(profile.chains.length).to eq(n) # (no change on its page changes)
      expect(restyler.status).not_to include('failed')
    end

    context 'with ring_styles :pages' do
      let(:setting) { :pages }

      it 'follows each page instead' do
        mapper.page = 2
        expect(profile.chains.last.values.map(&:first).uniq).to eq(['pan'])
        mapper.page = 0
        expect(profile.chains.last.values.map(&:first).uniq).to eq(['bar'])
      end
    end
  end

  context 'with ring_styles :pages' do
    let(:setting) { :pages }

    it 'restyles on encoder pages too' do
      mapper.focus = :perform
      mapper.page = 3
      expect(profile.chains.last.values.map(&:first).uniq).to eq(['pan'])
    end
  end

  it 'never restyles with :static, and sends the base styles back when set to it' do
    mapper.page = 1
    expect(profile.chains.length).to eq(1)
    restyler.setting = :static
    expect(profile.chains.last).to eq({ 2 => ['12dot', 0.5], 3 => ['12dot', 0.5], 4 => ['12dot', 0.5], 8 => ['bar', 0.5] })
    mapper.page = 0
    mapper.page = 1
    expect(profile.chains.length).to eq(2)

    restyler.setting = :design # (the page showing gets its styles again)
    expect(profile.chains.last.keys).to eq([2, 3, 4, 8])
    expect { restyler.setting = :always }.to raise_error(ArgumentError, /ring_styles are :design .*:pages .*:static/)
  end

  it 'resolves a ring from the page, then the set, then the param, else generic; encoder 8 keeps the master\'s bar while its column is empty' do
    focuses = MB::Sound::Surface::Mappings.parse(<<~RUBY)
      focus :design do
        page :mine do
          encoder 1, :"bass/p2", ring: :width
          encoder 2, :"bass/p2"
          encoder 3, :"bass/cutoff"
          encoder 4, :"bass/p9"
        end
      end
    RUBY
    table[:bass] = { cutoff: :highpass }
    m = MB::Sound::Surface::Mapper.new(model, side, focuses: focuses, track: :bass, worker: false, clock: clock, ring_table: -> { table })
    expect(m.ring_kinds).to eq(
      1 => %i[width mapping], 2 => %i[pan param], 3 => %i[highpass set], 4 => %i[generic generic],
      5 => %i[generic unbound], 6 => %i[generic unbound], 7 => %i[generic unbound], 8 => %i[level frame]
    )
    table.clear
    expect(m.ring_kinds[3]).to eq(%i[generic generic]) # (a cutoff whose filter is not known)
    side.ring_kinds[:"bass/cutoff"] = :lowpass # (as SessionSide says for a low-pass filter's cutoff)
    expect(m.ring_kinds[3]).to eq(%i[lowpass param])
  end

  it 'waits for a hand to leave an encoder before redefining it, sending the others at once' do
    mapper
    at(11.0)
    model.input(:encoder2, :value, 0.3) # (a hand on encoder 2: quiet until 11.5)
    mapper.page = 1
    expect(profile.chains).to eq([{ 3 => ['bar', 0.5], 4 => ['cut', 0.5], 8 => ['12dot', 0.5] }])
    expect(restyler).to be_waiting
    at(11.2)
    expect(restyler.flush).to be_nil
    at(11.6)
    restyler.flush
    expect(profile.chains.last.keys).to eq([2])
    expect(restyler).not_to be_waiting
  end

  it 'leaves the styles it knows as they were when a chain fails, and says so once' do
    mapper
    profile.answer = 'sysex: stopped after 3 of 26 messages: refused by the bridge: the device is gone (unplugged or powered off)'
    mapper.page = 1
    expect(profile.unit_rings).to eq(profile.base_rings)
    expect(said).to eq(["surface: ring styles not changed: #{profile.answer}; the unit's rings are taken as they were"])
    mapper.page = 0
    mapper.page = 1
    expect(profile.chains.length).to eq(2)
    expect(said.length).to eq(1)
    expect(restyler.status).to end_with("the last failed: #{profile.answer}")

    profile.answer = 'sysex: sent 26 messages, every one acknowledged'
    mapper.page = 0
    mapper.page = 1
    expect(profile.unit_rings[2]).to eq('pan')
    expect(restyler.status).not_to include('failed')
  end

  context 'before the unit\'s styles are known (no upload, setup: false)' do
    let(:profile) { RingSpecProfile.new(known: false) }

    it 'sends nothing' do
      mapper.page = 1
      expect(profile.chains).to eq([])
      expect(restyler).not_to be_waiting
    end
  end

  it 'sends one chain with the last styles for requests close together, after the page\'s values have gone out' do
    t = described_class.new(link, clock: -> { MB::U.clock_now }) # (its own thread, the real clock)
    begin
      link.feedback.busy = true
      kinds = ->(k) { (1..7).to_h { |n| [n, [k, :param]] }.merge(8 => %i[level frame]) }
      t.want(kinds.(:pan), :page)
      t.want(kinds.(:width), :page)
      t.want(kinds.(:quality), :page)
      expect(t).to be_waiting
      expect(profile.chains).to eq([]) # (within the coalescing time, then the values have not gone out yet)
      link.feedback.busy = false
      wait_until!('the chain', timeout: 5, poll: 0.005) { !t.waiting? }
      expect(profile.chains.length).to eq(1)
      expect(profile.chains.first.values.map(&:first).uniq).to eq(['qual'])
    ensure
      t.close
    end
  end
end
