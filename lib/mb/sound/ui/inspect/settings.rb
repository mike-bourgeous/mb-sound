module MB
  module Sound
    module UI
      module Inspect
        # Which settings a row shows and how near the front of its pages each
        # stands, by what the setting is: its declaration's class and name
        # (GraphNode::Declared::Declaration#address), never by what became a
        # knob when.
        #
        # - MAIN: the settings of each kind of node a hand looks for first.
        #   They stand with the panel's knobs, in the inspector's order;
        #   levels, cables' amounts, and envelope stages after the last of
        #   the panel's (.yields?).
        # - Every other declared number is detail (Entries::DETAIL): it starts
        #   on the next page of its section, behind all of those (Slots).
        # - Of several nodes alike (a stereo filter's two sides, a bell's ten
        #   partials: Classify's +twin+), the first is main; the others'
        #   settings are detail.
        # - A drum voice's inner numbers are all detail: its own settings
        #   (tune, decay, level, tone) are what he plays.
        #
        # An effect made by a builder (`.delay`, `.compress`: a
        # GraphNode::BuilderSection) has one row with all of its settings, by
        # the builder's words; the nodes inside show only what isn't one of
        # them (Shown).  A number with a cell shows its knob, however the node
        # takes it; the code's number for it is never offered beside it.
        module Settings
          FILTER = [%i[cutoff quality resonance gain drive]].freeze
          GATE = [%i[threshold attack release mix], %i[ratio range makeup]].freeze
          DUCK = [%i[amount threshold attack release]].freeze
          PHASER = [%i[rate depth feedback mix]].freeze

          # { class => [main settings, second ones] } (relevance 1 and 2), in
          # the order an effect's row lists them.  Tone's phase is main by its
          # place, the end of the front pages (Slots::PHASE).
          MAIN = {
            'Tone' => [%i[frequency width gain amplitude feedback scan sync_ratio], %i[phase]],
            'Envelope' => [%i[attack decay sustain release time level]],
            'Notes::Glide' => [%i[time]],
            'GraphNode::MapNode' => [%i[amount]], # (how far a cable written in the code moves its setting)
            'GraphNode::Wavetable' => [%i[scan]],
            'GraphNode::Resonator' => [%i[decay], %i[phase]], # (its pitch is the note's)
            'GraphNode::ModalResonator::Call' => [%i[decay glide_time], %i[beat glide]],
            'GraphNode::Dust' => [%i[rate], %i[min_gap]],
            'GraphNode::Drift' => [%i[rate]],
            'GraphNode::Grains' => [%i[density size position], %i[pan_spread]],
            'Drums::Kit' => [%i[accent]],

            'GraphNode::FourPole' => FILTER, 'Filter::SVF' => FILTER, 'Filter::Cookbook' => FILTER, 'Filter::Butterworth' => FILTER, 'Filter::FirstOrder' => FILTER,
            'GraphNode::FilterBank' => [[], %i[fundamental_hz ratio gain]],
            'GraphNode::Formant' => [%i[morph width], %i[shift]],

            'GraphNode::Shaper' => [%i[threshold], %i[limit min max increment dither]],
            'GraphNode::Decimator' => [%i[mix rate], %i[jitter]],
            'GraphNode::Crusher' => [%i[rate mix], %i[bits dither]],
            'GraphNode::DbShaper' => [%i[mix]],
            'GraphNode::Chebyshev' => [%i[drive], (1..15).map { |i| :"h#{i}" }],
            'GraphNode::Inertia' => [%i[rate]],
            'GraphNode::BlendMethods' => [%i[mix]],
            'GraphNode::TornWoofer' => [%i[drive], %i[damage]],
            'GraphNode::RoomSmash' => [%i[drive blend], %i[room smash punch]],

            'GraphNode::ChannelMixer::Pan' => [[], %i[position]],
            'GraphNode::ChannelMixer::Balance' => [[], %i[position]],
            'GraphNode::ChannelMixer::Position' => [[], %i[x y]],
            'GraphNode::ChannelMixer::Width' => [%i[amount]],

            'Filter::Delay' => [%i[delay wet dry]],
            'GraphNode::DelaySettings' => [%i[delay feedback wet dry mix]],
            'GraphNode::PingPongSettings' => [%i[time feedback wet dry mix], %i[spread]],
            'GraphNode::DualDelaySettings' => [%i[left right feedback level wet dry mix]],
            'GraphNode::HaasSettings' => [%i[time level]],
            'GraphNode::MultitapSettings' => [%i[time gain feedback]],
            'GraphNode::TapeEchoSettings' => [%i[time feedback mix drive], %i[tone]],
            'GraphNode::ReverbSettings' => [%i[decay dry wet mix], %i[room_size damping predelay lowpass highpass]],
            'GraphNode::ConvolveSettings' => [%i[mix wet dry]],

            'GraphNode::Flanger' => PHASER, 'GraphNode::PhaserSettings' => PHASER,
            'GraphNode::ChorusSettings' => [%i[rate depth mix dry wet]],
            'GraphNode::TremoloSettings' => [%i[rate depth mix]],
            'GraphNode::RotarySettings' => [%i[speed mix], %i[horn drum]],
            'GraphNode::FrequencyShifter' => [%i[mix], %i[hz]],
            'GraphNode::FreqShiftSettings' => [%i[mix], %i[hz]],
            'GraphNode::PitchShifter' => [%i[mix], %i[semitones]],

            'GraphNode::DynamicsSettings::Compress' => GATE, 'GraphNode::DynamicsSettings::Expand' => GATE, 'GraphNode::DynamicsSettings::NoiseGate' => GATE,
            'GraphNode::DynamicsSettings::Compand' => GATE,
            'GraphNode::DynamicsSettings::Duck' => DUCK, 'GraphNode::DynamicsSettings::Swell' => DUCK,
            'GraphNode::DynamicsSettings::Limit' => [%i[ceiling release]],
            'GraphNode::DynamicsSettings::Transients' => [%i[attack sustain], %i[attack_time sustain_time release]],
            'GraphNode::DynamicsSettings::MonoBelow' => [%i[frequency]],
            'GraphNode::DynamicsSettings::Bands' => [%i[frequency]],
            'GraphNode::DynamicsSettings::Squeeze' => [%i[depth time]],
            'GraphNode::DynamicsSettings::Ride' => [%i[target]],
          }.freeze

          # A bell's partials are many resonators: what tells one from another
          # doesn't make it a sound of its own (Classify's twins).
          PARTIAL = { 'GraphNode::Resonator' => %i[freq decay] }.freeze

          # Nodes whose row lists their settings in MAIN's order, as an
          # effect's does (others have their own: Traversable#param_info).
          LISTED = %w[GraphNode::Decimator].freeze

          # Builders that make a sound, not an effect: its settings stay in
          # the sections they shape (an 808's cutoff in FILTER, its drive in
          # AMP).
          VOICES = %w[Bass808 Boom].freeze

          # Builders around effects of the user's own, which have rows of
          # their own: `.blend(0.4) { ... }`'s mix has none yet.
          AROUND = %w[GraphNode::BlendMethods].freeze

          # How one row shows its settings: +cells+ those of the effect whose
          # row it is ({ setting => knob }, in MAIN's order; nil for others),
          # +gone+ the names its builder's call has for them (`delay(0.3)`'s
          # time, its section's delay), +hide+ the knobs shown on an effect's
          # row instead of this one, +owner+ the builder, +section+ its
          # section (nil for others).
          Shown = Data.define(:cells, :gone, :hide, :section) do
            def owner = section&.builder
          end

          class << self
            # True if +k+ is a sound's inner number (a cell no panel shows:
            # Session::Knobs.panel_knob?).
            def inner?(k) = !Session::Knobs.panel_knob?(k)

            # The Declaration of the setting knob +k+ is the cell of, or nil.
            def declaration(k)
              c = k&.cell or return nil
              c.container.respond_to?(:entry) ? c.container.entry(c.path)&.declaration : nil
            end

            # True if a class declares inner knob +k+'s setting on the node a
            # row shows (not a level on a sum or a cable's amount, which are
            # that wire's alone).
            def declared?(k)
              d = declaration(k)
              d.respond_to?(:owner) && !d.owner.nil? && d.owner != GraphNode::MapNode
            end

            # The relevance (Entry) of setting +member+ of class +owner+: 1 or
            # 2 for a main one (3 for a rare one, a phase or a jitter), else
            # Entries::DETAIL.
            def relevance_of(owner, member)
              first, second = MAIN[short(owner)]
              first&.include?(member) ? 1 : second&.include?(member) ? (member.to_s.match?(Entries::RARE) ? 3 : 2) : Entries::DETAIL
            end

            # The relevance of inner knob +k+ on a page; of a level on a sum
            # and an amount of a cable, which no class declares, 1.  The base of
            # a cable into a setting (.cable_base?): as that setting, by name.
            def relevance(k)
              d = declaration(k)
              return 1 unless d.respond_to?(:owner) && d.owner
              return Entries.relevance(Session::Name[k.name].parts.last, :live, nil) if cable_base?(k, d)

              relevance_of(d.owner, d.member)
            end

            # True if inner knob +k+ (of declaration +d+) is the base of a cable
            # into a setting (`lp4(900, resonance: env.around(0.6, 40.db))`: the
            # 0.6, :"lead/lp4/resonance"): the setting itself, which the cable
            # moves.  One into a sum or product has no setting's name
            # (:"lead/around/base").
            def cable_base?(k, d = declaration(k))
              d.respond_to?(:owner) && d.owner == GraphNode::MapNode && d.member == :base && Session::Name[k.name].parts.last != 'base'
            end

            # True for inner knob +k+ that gives way to a panel's knobs: a level
            # on a sum or of an oscillator, how far a cable written in the code
            # moves something, a stage of an envelope.  A sound has many of
            # them and its panel says which matter, an FM operator's depth
            # included (where a sound has no knob of its own among them, they
            # keep their places: Slots#panel_first).
            def yields?(k)
              return false unless inner?(k)

              d = declaration(k)
              return false if cable_base?(k, d)
              return true unless declared?(k)

              d.owner == MB::Sound::Envelope || d.owner == MB::Sound::Tone && d.role == :level || knock?(k, d)
            end

            # True if inner knob +k+ (of declaration +d+) is how long a resonator
            # rings that the code tunes with a number, not to the note: a knock
            # in a sound, no voice of it.
            def knock?(k, d = declaration(k))
              return false unless d.owner == GraphNode::Resonator && d.member == :decay

              f = k.cell.container.entry(Session::Name.join(*Session::Name[k.cell.path].parts[0...-1], :freq))&.knob
              !f.nil? && inner?(f)
            end

            def short(owner) = owner == Notes::KeyedLfo ? 'Tone' : owner.name.to_s.delete_prefix('MB::Sound::')

            # What tells row nodes apart when their own numbers are knobs,
            # each by the number the code gave it: [name, number, knob] for
            # parameter +name+ of node +n+ with value +v+ (a ParamValue).
            def like(n, name, v)
              return [name] if PARTIAL[short(n.class)]&.include?(name)

              k = v.label.is_a?(Symbol) && n.respond_to?(:cell_of) ? n.cell_of(name) : nil
              return [name, k.cell.defined, nil] if k&.cell && inner?(k)

              v.label.is_a?(Symbol) ? [name, nil, v.label] : [name, v.value, v.label]
            rescue StandardError
              [name, nil, v.label]
            end

            # [Shown or nil] for each of +rows+ (Classify::Row).  +hidden+: the
            # nodes on no row, for effects whose output is one of them (a
            # squeeze's product).
            def shown(rows, hidden = [])
              reads = rows.map { |r| sections_of(r.nodes.first) }
              behind_hidden(rows, reads, hidden).each { |i, s| reads[i] = [reads[i][0] || s, [*reads[i][1], s]] }
              homes = {}.compare_by_identity
              reads.each_with_index { |(out, read), i|
                homes[out] = i if out
                read.each { |s| homes[s] ||= nil }
              }
              homes.each_key { |s| homes[s] ||= reads.rindex { |_, read| read.include?(s) } }
              homes.select! { |s, i| i && !VOICES.include?(short_builder(s)) && !AROUND.include?(short_builder(s)) }
              cells = homes.to_h { |s, _| [s, cells_of(s)] }.compare_by_identity
              # (an inner number of an effect on no other row; a panel's knob
              # that feeds an effect and a filter on both)
              inner = cells.each_value.flat_map(&:values).select { |k| inner?(k) }.to_h { |k| [k.name, true] }.freeze
              reads.each_with_index.map { |(out, read), i|
                all = [out, *read].compact.uniq(&:__id__).select { |s| cells[s] && !cells[s].empty? }
                next (Shown.new(cells: nil, gone: [].freeze, hide: inner, section: nil) unless inner.empty?) if all.empty?

                mine = all.find { |s| homes[s] == i }
                Shown.new(cells: mine && cells[mine], gone: mine ? gone(mine, rows[i].nodes.first) : [].freeze, section: mine,
                          hide: inner.merge(all.flat_map { |s| cells[s].values.map(&:name) }.to_h { |k| [k, true] }).freeze)
              }
            end

            # The params of +snap+ (a Params of node +n+) as its row shows
            # them: a number a node takes once a block by its knob; a number
            # worked out from a knob by the knob, not as if the knob were it;
            # an effect's settings on its row alone (+shown+, or nil).
            def apply(n, snap, shown)
              v = snap.values
              out = v
              written = chained(n)
              v.each do |name, x|
                next if !x.value.is_a?(Numeric) || x.label.is_a?(Symbol) || (k = cell(n, name) || written[name]).nil?

                # (`bandpass_series(200)`'s number, beside the parameter it is)
                out = v.each_value.any? { |y| y.label == k.name } ? out.except(name) : out.merge(name => GraphNode::Traversable.describe_param(k))
              end
              worked_out(n).each { |name, from| out = out.merge(name => from) if out.key?(name) }
              if shown
                moved = Inspect.param_knobs(n).filter_map { |name, k| name if shown.hide.key?(k) } # (a time in beats, through the tempo)
                out = out.reject { |name, x| shown.hide.key?(x.label) || moved.include?(name) }
                if shown.cells
                  # (a number of the node inside, no setting of the effect's:
                  # its DC blocker's cutoff, offered and refused)
                  words = GraphNode::BuilderSection.declarations(shown.owner)
                  out = out.reject { |name, x| x.value.is_a?(Numeric) && x.label.nil? && x.detail != Inspect::LITERAL && !words.key?(name) }
                  out = shown.cells.transform_values { |k| GraphNode::Traversable.describe_param(k) }.merge(out.except(*shown.gone, *shown.cells.keys))
                end
              end
              of = shown&.owner || (n.class if LISTED.include?(short(n.class)))
              order = of && MAIN[short(of)]&.flatten(1)
              if order && out.keys != (sorted = out.keys.sort_by.with_index { |name, i| [*(panel?(out[name], shown) ? [0, 0] : [1, order.index(name) || order.length]), i] })
                out = sorted.to_h { |name| [name, out[name]] }
              end
              out.equal?(v) ? snap : snap.with(values: out.freeze)
            end

            # The label of node +n+'s row: the builder's word on an effect's
            # row whose node no call of that word made (a ping-pong's width).
            def label(n, shown, label)
              s = shown&.section or return label
              Classify.call_name(n).to_s == s.word.to_s || (n.respond_to?(:named?) && n.named?) ? label : Internal.plain_copy(s.graph_node_name.to_s)
            end

            # { name => knob } of the numbers the code gave node +n+ that are
            # settings of it by another name: a chained setter's (`.pwm(0.3)`'s
            # width_pwm, its width), and the arguments of the call that made it
            # (`delay(0.3)`'s time, its delay).
            def chained(n)
              return {} unless n.respond_to?(:declared) && n.respond_to?(:cell_of)

              lb = Arrangement::LiteralBinding
              calls = nil
              made = lb.call_of(n)
              names = nil
              n.declared.filter_map { |name, d|
                if d.place.is_a?(Array) && d.place.length == 2
                  word, arg = d.place
                  c = (calls ||= lb.calls_of(n).to_h { |x| [(x.written || x.name).to_sym, x] })[word] or next
                  arg = (lb.positional_names(c) || [])[arg] if arg.is_a?(Integer)
                  as = arg && :"#{arg}_#{word}"
                elsif made && !d.option?
                  at = d.place_in((made.written || made.name).to_sym)
                  as = at.is_a?(Integer) ? (names ||= lb.positional_names(made) || [])[at] : nil
                  as = nil if as == name || n.declared.key?(as)
                end
                k = as && cell(n, name)
                [as, k] if k
              }.to_h
            rescue StandardError
              {}
            end

            # True for param +v+ of an effect's row that a panel's knob turns:
            # it comes before the effect's own numbers.
            def panel?(v, shown)
              k = shown&.cells && v.label.is_a?(Symbol) ? shown.cells.each_value.find { |x| x.name == v.label } : nil
              !k.nil? && !inner?(k)
            end

            # The Declaration of node +n+'s number +name+, or nil.
            def own(n, name)
              d = name && n.respond_to?(:declared) ? n.declared[name] : nil
              d unless d.nil? || d.option?
            rescue StandardError
              nil
            end

            # The knob that setting +name+ of node +n+ is the cell of, or nil
            # (none, or a choice: a choice shows as one).
            def cell(n, name)
              return nil unless n.respond_to?(:cell_of) && own(n, name)

              k = n.cell_of(name)
              k if k&.name
            rescue StandardError
              nil
            end

            # { param => ParamValue } of node +n+'s params that are worked out
            # from one setting (GraphNode::FromHeld: a cutoff from an 808's
            # tone).
            def worked_out(n)
              from_held(n).to_h { |name, f, k|
                [name, GraphNode::Traversable::ParamValue.new(value: k ? nil : f.held_number, type: :control, unit: nil, range: nil, label: nil,
                                                              detail: (k ? "from #{k.name}" : 'worked out').freeze)]
              }
            end

            # The knobs of the amounts by which signals move param +name+ of
            # node +n+, through map node chain +s+, where they are what the
            # param is about: its base is off (an FM operator's depth is
            # added to no phase of its own) or is no main setting.  Else []: a
            # cutoff turns, however it moves, and a pitch is the note's.
            def amounts(n, name, s)
              d = n.respond_to?(:declared) ? n.declared[name] : nil
              return [] if d.nil? || d.role == :pitch

              base = Inspect.chain_base_knob(s)&.cell&.defined
              (d.off && base == d.off) || relevance_of(d.owner, d.member) == Entries::DETAIL ? amount_readers(s).map(&:knob) : []
            end

            # Those of an oscillator moved by several (two operators into one):
            # all but the first, as settings of the row.
            def more_amounts(n)
              return [] unless n.is_a?(Tone) && (s = n.params[:phase_mod]).is_a?(GraphNode::MapNode)
              return [] if amounts(n, :phase_mod, s).empty?

              amount_readers(s).drop(1).map { |r| [Session::Name[r.knob.name].leaf, r] }
            rescue StandardError
              []
            end

            # [[the knob's last name, its reader], ...] those params read, as
            # settings of the row (Classify::Row#knobs).
            def worked_from(n)
              from_held(n).filter_map { |_, _, k, r| [Session::Name[k.name].leaf, r] if k }.uniq { |_, r| r.knob.name }
            end

            # +src+ past Tees, builders' settings, and numbers worked out from
            # one setting.
            def unwrap(src, held: true)
              4.times do
                src = GraphNode.climb_tee_tree(src)
                if src.is_a?(GraphNode::BuilderSection::Setting) then src = src.declared_value
                elsif held && src.is_a?(GraphNode::FromHeld) && src.reads then src = src.reads
                else return src
                end
              end
              src
            end

            # Whose settings node +n+ has: the knobs of its first number and of
            # the first of each effect it is part of, by name (nil without any).
            def whose(n)
              out, read = sections_of(n)
              names = [out, *read].compact.uniq(&:__id__).filter_map { |s| cells_of(s).each_value.first&.name }
              name = n.respond_to?(:declared) && n.respond_to?(:cell_of) ? n.declared.each_key.lazy.filter_map { |k| n.cell_of(k)&.name }.first : nil
              names << name if name
              names.empty? ? nil : names
            rescue StandardError
              nil
            end

            # The outputs of multi-output node +n+ ([] for others).
            def outputs_of(n)
              return n.taps if n.is_a?(GraphNode::MultitapDelay)

              n.respond_to?(:outputs) ? n.outputs.to_a : []
            rescue NotImplementedError, StandardError
              []
            end

            private

            # { row index => section } of the effects no row's node is an
            # output of or reads: the row nearest their output.
            def behind_hidden(rows, reads, hidden)
              known = reads.flatten(2).compact.to_h { |s| [s.builder, true] }
              found = hidden.filter_map { |n| n.builder_section if n.respond_to?(:builder_section) }.uniq(&:__id__)
              found.reject! { |s| known[s.builder] || cells_of(s).empty? }
              return {} if found.empty?

              row_of = {}
              rows.each_with_index { |r, i| r.nodes.each { |n| row_of[n.__id__] = i } }
              found.each_with_object({}) { |s, h| (i = nearest(s, row_of)) && h[i] ||= s }
            end

            # The row nearest section +s+'s output, going back to its inputs.
            def nearest(s, row_of)
              seen = s.inputs.to_h { |n| [n.__id__, true] }
              queue = GraphNode::BuilderSection.channels(s.output).map { |n| GraphNode.climb_tee_tree(n) }
              until queue.empty?
                n = queue.shift
                next if n.nil? || seen[n.__id__]

                seen[n.__id__] = true
                return row_of[n.__id__] if row_of[n.__id__]

                Classify.ins(n).each { |_, role, x| queue << x unless role == :param }
              end
              nil
            end

            # The readers of the amounts of map node chain +s+.
            def amount_readers(s)
              out = []
              16.times do
                break unless s.is_a?(GraphNode::MapNode)

                a = GraphNode.climb_tee_tree(s.amount)
                out << a if a.is_a?(GraphNode::Knob::Reader)
                s = GraphNode.climb_tee_tree(s.base)
              end
              out.reverse
            end

            # [[param, FromHeld, knob or nil, its reader], ...] of node +n+.
            def from_held(n)
              return [] unless n.respond_to?(:sources) && n.respond_to?(:port_role)

              n.sources.filter_map { |name, src|
                next if src.is_a?(Numeric) || n.port_role(name) != :param

                f = unwrap(src, held: false)
                next unless f.is_a?(GraphNode::FromHeld) && f.reads

                r = GraphNode::Traversable.what_it_reads(f)
                k = r.is_a?(GraphNode::Knob::Reader) ? r.knob : nil
                # (its own setting's number as the kernel takes it: a drive)
                next if k && n.respond_to?(:cell_of) && k.equal?(n.declared.key?(name) ? n.cell_of(name) : nil)

                [name, f, k, r]
              }
            rescue StandardError
              []
            end

            # [the section node +n+ is an output of (or nil), those whose
            # settings it reads].
            def sections_of(n)
              out = n.respond_to?(:builder_section) ? n.builder_section : nil
              out ||= outputs_of(n).lazy.filter_map { |o| o.builder_section if o.respond_to?(:builder_section) }.first
              read = []
              # (a multitap's times are its taps', a compressor's are read by its
              # outputs)
              [n, *(outputs_of(n) if n.is_a?(GraphNode::MultitapDelay) || n.is_a?(GraphNode::Dynamics))].flat_map { |x| x.respond_to?(:sources) ? x.sources.values : [] }.each do |src|
                next if src.is_a?(Numeric)

                s = GraphNode.climb_tee_tree(src)
                (s.is_a?(GraphNode::FromHeld) ? s.sources.values : [s]).each { |x| read << x.section if x.is_a?(GraphNode::BuilderSection::Setting) }
              end
              [out, read.uniq(&:__id__)]
            rescue StandardError
              [nil, []]
            end

            def short_builder(s) = s.builder.respond_to?(:name) ? s.builder.name.to_s.delete_prefix('MB::Sound::') : ''

            # { setting => knob } of section +s+'s numbers that turn.
            def cells_of(s)
              s.declared.filter_map { |name, d| (k = s.cell_of(name)) && k.name && [name, k] unless d.option? }.to_h.freeze
            rescue StandardError
              {}.freeze
            end

            # The names section +s+'s builder call (the one that made +n+) has
            # for its settings where they are arguments by place.
            def gone(s, n)
              lb = Arrangement::LiteralBinding
              call = lb.call_of(n) || ((o = outputs_of(n).first) && lb.call_of(o)) or return [].freeze
              names = lb.positional_names(call) || []
              s.declared.filter_map { |name, d| at = d.place_in(call.name) and at.is_a?(Integer) && s.cell_of(name) ? names[at] : nil }.freeze
            rescue StandardError
              [].freeze
            end
          end
        end
      end
    end
  end
end
