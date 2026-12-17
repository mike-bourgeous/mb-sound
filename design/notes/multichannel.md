# Multichannel

<!-- summary -->
Every node has `outputs`/`channel_count`; `GraphNode::Channels` is the bundle (`stereo(l, r)`, `channels(a, b, c)`; Array-like but deliberately not Enumerable: `.to_a` for `shuffle` etc.).  DSL calls on bundles run per channel with NumPy-style broadcasting (per-channel arguments via bundles or `per_channel(list | a..b)`; `per_voice` in synth voices); `reverb` is the exception (one reverb for all channels).  Conversions are `GraphNode::ChannelMixer` nodes (`pan`/`balance`, `width`, `mono`, `swap`, `mid_side`, `matrix`, `place`, `left`/`right`); sample all outputs of a mixer in turn.  Pan laws (`ChannelMixer::PanLaws`): mono `:equal_power` (default), `:minus_4_5db`, `:linear`; stereo `balance(x, law:)`/`pan(x, law:)` take `:balance` (default) or ACID's `:constant_power`, `:balance_0db`/`_3db`/`_6db`, `:add_channels` (provisional), all planned bit for bit.
<!-- /summary -->

## Quick reference

- Bundles: `stereo(l, r)`, `channels(a, b, c)`, `[l, r].channels`, `per_channel(list | a..b)`, `per_voice` in voices; `.to_a` for Enumerable methods.
- Mixers (`GraphNode::ChannelMixer`): `pan`, `balance`, `width`, `mono`, `swap`, `mid_side`, `matrix`, `place`, `left`/`right`.
- Pan laws: `PanLaws.gains(law, x)` (mono, [l, r]), `PanLaws.stereo(law, x)` (stereo, a 2x2 matrix), `PanLaws::LAWS`/`STEREO_LAWS`; `stereo.balance(4.bars.lfo, law: :add_channels)`; spec `spec/lib/mb/sound/graph_node/channel_mixer/pan_laws_spec.rb`, plan cases in `spec/lib/mb/sound/plan/channel_mixer_ops_spec.rb`.
- Mix width: mono and stereo convert (a stereo graph into a mono mix mixes down, `Session#add`); a graph wider than stereo and the mix is an error, not a silent drop (`Session#wide_graph?`): `Session#wide_graph_message`, `Session::WideGraph` (`Session#add`, graph tracks in `Arrangement#track`, `PatchCheck#wide_error` for patches and inserts); spec `session_spec.rb` "wider than the mix", `patch_check_spec.rb`.
- Code `lib/mb/sound/graph_node/channels.rb`, `lib/mb/sound/graph_node/channel_mixer/`; spec `spec/lib/mb/sound/graph_node/channels_spec.rb`; demo `bin/songs/stereo_song.rb`; help `help :stereo`.

## Intent

Any node works on any number of channels without a second version of it: a bundle of channels takes the same DSL calls as one node, and channel counts combine by one broadcasting rule.  Changing how channels relate (panning, width, mid/side, matrices) is a mixer node with a named law, reusable and planned like any other node.  A channel is never dropped silently: mono and stereo convert where that is the obvious reading ("Stereo and mono should be handled differently and upconvert automatically in most cases"), and anything else is an error that says what to write.  (Intent proposed from the note's design and his quoted words.)

## Current design

### Bundles and per-channel calls

- Every GraphNode has `outputs` (`[self]` for one channel) and `channel_count`; nodes with several outputs (stereo file inputs, multi-output reverbs, `MultiOutput`s) act as bundles.
- `GraphNode::Channels` (`lib/mb/sound/graph_node/channels.rb`) is the bundle class: `stereo(l, r)`, `channels(a, b, c)`, `[l, r].channels`, `node.stereo`.  It is Array-like (`[]`, `each`, `map`, `l, r = bundle`) but deliberately not Enumerable, because `Enumerable#filter` is `select` and would shadow the DSL's `filter`.
- `GraphNode::ChannelDispatch` (loaded last in `graph_node.rb`) generates a per-channel version of every `*Methods` module method, so DSL calls on a bundle run per channel and return a bundle.
- Channel counts combine like NumPy broadcasting: 1 is reused, N-N runs per channel, other mismatches raise, naming the method and each term's count as the recorded call that made it ("Can't combine 2 and 4 channels in +: the left side (.stereo) has 2, the right side (.freq_shift(0.5, output: :both)) has 4").
- `map` on a bundle gives an Array, and `+` on that Array joins lists; a track's effect insert returning one is refused by its patch check.
- Per-channel arguments are bundles, `channels(0.010, 0.013)` of plain values, or lazy `spread(a..b)`.  `per_channel(list | range | nodes)` (written `per_channel(list | a..b)` for values) is the one spelling for all three (values -> `ChannelValues`, a Range -> `ChannelSpread`, nodes -> a bundle), with `channels`/`spread` kept as aliases; it pairs with `per_voice(list | a..b)` in synth voice blocks, which gives per-lane values (midi.md).  Filter objects are Marshal-copied per channel.
- `reverb` is the deliberate exception: a bundle's channels all feed one reverb, as a room hears them.
- `master { |mix| ... }` gets the whole mix as a bundle.  `node.draw` draws every channel's nodes (drawing.md lists folding a per-channel call into one box as a gap).

### Channel mixers

- Conversions are `GraphNode::ChannelMixer` nodes (`lib/mb/sound/graph_node/channel_mixer/`): one N-in/M-out gain-matrix node per call, a subclass per mixing law declaring its channel counts, `param`s (numbers or nodes read every sample; numeric gains are computed once) and `option`s, with `#params`/`#gains`/class-level `.params` for introspection.
- The DSL: `pan(pos, law:)` (`ChannelMixer::Pan`; laws `:equal_power` default, `:minus_4_5db`, `:linear`; on stereo bundles it balances, the common DAW default, also `balance`), `width(w)`, `mono`/`mixdown`, `swap`, `mid_side`/`from_mid_side`, `matrix(rows)` (any N->M, entries numbers, complex, or nodes), `place(x:, y:)` (alias `position`; phase-amplitude Lt/Rt positioning), plus `left`/`right`.  `matrix` and `place` are the only matrix and complex panners (no `MatrixMixer` or `ComplexPan` beside them).
- Complex gains send every input through the same Hilbert stage (`ChannelMixer::Analytic`) and output real parts unless an input was complex.
- Mixer outputs advance to a new frame when an output is sampled again, so sample all outputs of a mixer in turn (as a Session does).
- Mixers with real number gains are planned (`plan_layer.md`): the mixer roots a fused region computing every output, so a unison's oscillators fuse with their pitch and the mix.

### Stereo pan laws

His reason for having them: "These would be good pan laws to include in the standard channelmixer node" (the ACID pan laws measured by the .acd study).  `ChannelMixer::Balance` has `option :law` (one of `PanLaws::STEREO_LAWS`, default `:balance`); `Channels#balance(x, law:)` picks one, and `Channels#pan(x, law:)` on a stereo bundle passes the stereo names through (the mono names, the default `:equal_power` included, give the default `:balance`).  A stereo law on a mono `pan` raises with the mono choices; mixer options are `MB::Sound::Param`s, so a misspelled law suggests the nearest.  `PanLaws.stereo(law, x)` gives `[[L to L, R to L], [L to R, R to R]]` (x in -1..1, + right):

| law | ACID name | center | x >= 0 (mirrored for x < 0) |
|---|---|---|---|
| `:balance` | (mb-sound's DAW balance) | 1 | L' = min(1, sqrt(2) cos((x + 1)pi/4)) L, R' = R |
| `:constant_power` | Constant Power, Film (same in stereo) | -3 dB | L' = cos((x + 1)pi/4) L, R' = sin((x + 1)pi/4) R |
| `:balance_0db` | Balance 0 dB | 1 | L' = (1 - x) L, R' = R |
| `:balance_3db` | Balance -3 dB | g = 0.7071 | L' = g(1 - x) L, R' = (g + (1 - g)x) R |
| `:balance_6db` | Balance -6 dB | 0.5 | L' = (1 - x)/2 L, R' = (1 + x)/2 R (the mono `:linear` law per channel) |
| `:add_channels` | Add Channels (ACID's default) | 1 | L' = (1 - x) L, R' = R + x L |

"Applied to each stereo channel" (constant power) means a diagonal matrix: each input channel keeps its own side's gain of the mono `:equal_power` law, nothing crosses (the study's `pan_matrix` is `[cos a, 0, 0, sin a]`); likewise `:balance_6db` is the mono `:linear` law per channel.  Only `:add_channels` crosses channels: the far channel moves into the near one, so a hard pan is the mono sum L + R on one side, and L + R is unchanged at every position (his description: it "gradually mixes a stereo input to mono at extreme left/right pan so no sound disappears except by possible phase cancellation").

Source of truth: branch `research-acd-format-linux` df0870d6, `research/acd-format/acd/audio_render.rb` `pan_matrix`/`pan_matrices`.  **`:add_channels` is provisional**: modeled from ACID's description, not measured against a render.  `pan_laws_spec.rb` checks every law against formulas written out independently and a copy of `pan_matrix`.

Plan layer: fixed positions plan as `Op::Mix` weights, like every numeric mixer.  Moving positions: `:balance` and `:constant_power` use `Op::PanGain` (`:balance`, `:equal_power`); the straight-line laws are written once in `PanLaws.linear_stereo` over anything with `*`, `+`, and a clip block, so the unplanned mixer (numbers, NArrays) and `Balance#plan_describe_moving` (plan Values: clips, products, sums) run the same float32 steps, bit for bit without a new op or C change (for `:balance_3db`, 3 clips and 11 products and sums before the two output products).  Swept by the graph sweep ("balance laws") and the relation fuzz (half its pan steps balance a stereo input by a random stereo law).

### Graphs wider than the mix

- The mix, every bus, and CUE read channel `c % data.length` of a player's data for each of their `Session#channels` channels (`Session#render_player`, `Buses#deliver_player`, `#deliver_trigger`, `Cue#add_cue`): a mono graph plays on every channel, a graph as wide as the mix one channel each.
- Mono and stereo convert: a mono graph plays on both sides of a stereo mix, and a stereo graph into a mono mix (`render(..., channels: 1)`, `Session.new(channels: 1)`; live sessions and renders are stereo by default) mixes down to (L + R) / 2 through `Channels#mono` (`Session#add`).
- `Session#wide_graph?` is the one rule for the rest: a graph wider than the mix and than stereo is an error, through `MB::Sound.live_error` (raises in scripts and specs, warns in live mode and the caller skips the change), because a silent drop once hid half of a 12-channel track playing into stereo (an effect insert returning an Array).  His rule: "Live error, until we have multichannel well defined".
- Checked where a graph enters, never per buffer: `Session#add` (every player: `bg`, track launches, rebuilds, monitors, CUE copies, warm-up boxes) refuses it before anything changes (`Session::WideGraph`), naming the player and both counts and suggesting `.mono`, `.mono.stereo`, or `.matrix(rows)`; `track :x, graph` refuses a wide graph before storing the track; patches and their effect inserts are checked where they are stored (`PatchCheck#wide_error` after the check's build: `track` and `fx` print or raise "track :p: its patch builds 3 channels, more than stereo, and the mix 2, ...; nothing was changed").
- Master and bus chains raise for the wrong width ("The master block returned 3 channels for a 2-channel session"; buses name themselves, `bus(:b) block`).

## Measurements

- The balance and constant-power laws null against ACID's render of a pan-law reference project to the study's -12.7 dB floor (branch `research-acd-format-linux` df0870d6).
- `pan_laws_spec.rb`: every law equal to the independent formulas for numbers, within 2e-7 for SFloat positions (`bundle exec rspec spec/lib/mb/sound/graph_node/channel_mixer/pan_laws_spec.rb`).
- Relation fuzz: 43 graphs balancing a stereo input by a random stereo law among seeds 1..1200 held every relation (`FUZZ=1200 bundle exec rspec spec/lib/mb/sound/relation_fuzz_spec.rb`, at the pan-laws merge).

## Open and deferred

- How a graph wider than the mix folds into it: a sound decision for the Bench; until then it is an error.
- `:add_channels` measurement: a reference project with ACID's default law panned hard left, hard right, and half way would settle whether ACID scales the sum.
- Surround layouts, matrix presets, and encoder-aware `place` laws: wait for the surround project with his private panner work.
- Dual/stereo pan modes, `.widen`: not built; return with a stereo-imaging round (`.haas` and `ping_pong` are built, delays.md).
- `Mixer` accepting bundles: not built; returns when summing bundles by hand gets in the way.
- Mixer fusion beyond the planned real-gain mixers (graph optimizer) and vectorized N-channel nodes: wait for a performance need.
