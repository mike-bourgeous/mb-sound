module MB
  module Sound
    class Filter
      # Implements low- and high-pass filters with a maximally flat Butterworth
      # response.
      class Butterworth < FilterChain
        attr_reader :sample_rate, :center_frequency, :filter_type

        # Declared parameters (live knobs M5; read and written on the
        # SampleWrapper around it, as Filter::SVF's are), once a block.
        extend GraphNode::Declared::ClassMethods
        param :cutoff, -> { (20.0.hz..20000.0.hz).at(1000.0.hz) }, role: :tone, deliver: true, place: { nil => nil }, description: 'Cutoff frequency',
          read: -> { @base_filter.center_frequency }, write: ->(v) { @base_filter.turn_cutoff(v) }
        option :filter_type, %i[lowpass highpass], role: :tone, place: { nil => nil }, description: 'What the filter passes',
          read: -> { @base_filter.filter_type }, write: ->(t) { @base_filter.filter_type = t }
        exempt :order, 'how many sections it has'
        exempt :f_samp, 'wiring'
        exempt :f_center, 'another name of the cutoff'

        # Another cutoff in Hz from the next block on, kept below the limit.
        def turn_cutoff(hz)
          self.center_frequency = [hz, 0.499 * @sample_rate].min unless hz == @center_frequency
        end

        # The other type, from the next block on, keeping the state.
        def filter_type=(type)
          raise 'Invalid filter type' unless type == :highpass || type == :lowpass
          return if type == @filter_type
          @filter_type = type
          @filters.each { |f| f.filter_type = type }
        end

        def initialize(filter_type, order, f_samp, f_center)
          raise 'Invalid filter type' unless filter_type == :highpass || filter_type == :lowpass

          @filter_type = filter_type
          @sample_rate = f_samp
          @center_frequency = f_center

          filters = Butterworth.qvalues(order).map { |q|
            MB::Sound::Filter::Cookbook.new(filter_type, f_samp, f_center, quality: q)
          }

          if order.odd?
            ft1p = filter_type == :highpass ? :highpass : :lowpass
            filters << MB::Sound::Filter::FirstOrder.new(ft1p, f_samp, f_center)
          end

          super(*filters)
        end

        # Redesigns every stage for a new sample rate, keeping the center
        # frequency (limited to below Nyquist).
        def sample_rate=(rate)
          return if @sample_rate == rate
          @sample_rate = rate.to_f
          self.center_frequency = [@center_frequency, 0.499 * rate].min
        end
        alias at_rate sample_rate=

        def center_frequency=(f_center)
          @center_frequency = f_center

          @filters.each do |f|
            case f
            when MB::Sound::Filter::FirstOrder
              f.set_parameters(f.filter_type, @sample_rate, @center_frequency)

            when MB::Sound::Filter::Cookbook
              f.set_parameters(f.filter_type, @sample_rate, @center_frequency, quality: f.quality)

            else
              raise "BUG: unexpected filter type #{f.class} in Butterworth filter"
            end
          end
        end

        # Returns an array containing the Q values of cascaded biquads needed to
        # produce a Butterworth filter of the given order (omits first-order pole
        # for odd orders).
        #
        # See https://www.earlevel.com/main/2016/09/29/cascading-filters/
        def self.qvalues(order)
          poles(order).first(order / 2).map { |p| 1.0 / (2.0 * Math.cos(Math::PI - p)) }
        end

        # Returns an array containing the angles of the s-plane poles of a
        # Butterworth filter of the given order.
        def self.poles(order)
          spacing = Math::PI / order
          extent = spacing * (order - 1)
          start = Math::PI - 0.5 * extent
          poles = Array.new(order)
          for o in 0...order
            poles[o] = start + o * spacing
          end
          poles
        end
      end
    end
  end
end
