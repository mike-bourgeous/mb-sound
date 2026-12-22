module MB
  module Sound
    module GraphNode
      class ChannelMixer
        # Mixes N inputs into M outputs with any M×N matrix (one row per
        # output, one column per input).  Entries are numbers, complex
        # numbers (inputs then become analytic signals; see ChannelMixer), or
        # graph nodes giving a gain per sample.
        #
        # Created with GraphNode#matrix.
        #
        # Examples (bin/sound.rb):
        #     l, r = stereo(a, b).matrix([[1, 0.5], [0.5, 1]])     # a bit of crossfeed
        #     c = stereo(a, b).matrix([[0.5, 0.5]])                # 2 -> 1
        #     l, r = stereo(a, b).matrix([[1, 0], [0, 2.hz.lfo]])  # a node gain
        class Matrix < ChannelMixer
          include Turns
          channels :any => :any

          # Declared parameters (live knobs M5; GraphNode::Declared): each real
          # entry's gain, counted along the rows (:"cell[2]/gain" is the
          # second row's first of a 2x2).  A complex entry stays as written.
          Declared::ClassMethods.instance_method(:param).bind_call(
            self, :gain, -> { (-2.0..2.0).at(1.0) }, per: :cell, count: -> { @rows.length * @rows[0].length }, role: :level,
            place: ->(_i) { [:cell] }, description: 'Gain of the entry',
            read: ->(i) { cell_value(i) }, write: ->(node, i) { read_cell(i, node) }
          )

          # The matrix rows as given (numbers and graph nodes).
          attr_reader :matrix

          # Creates a matrix mixer for +inputs+ with +matrix+: an Array of
          # Arrays, a Ruby ::Matrix, a 2D Numo::NArray, or a
          # MB::Sound::ProcessingMatrix.  Pass +complex: true+ if node entries
          # produce complex gains.
          def initialize(inputs, matrix:, complex: false, sample_rate: nil)
            super(inputs, sample_rate: sample_rate, matrix: matrix, complex: complex)
          end

          def gains_for(**values)
            @rows.map { |row| row.map { |g| g.is_a?(Symbol) ? values.fetch(g) : g } }
          end

          def to_s
            name = "Matrix #{@rows.length}x#{@rows.first.length}"
            nodes = @param_values.length
            nodes > 0 ? "#{name} (#{nodes} node gain#{nodes == 1 ? '' : 's'})" : name
          end

          # Moving gains: each entry times its input, summed along the row as
          # #mix sums them.
          def plan_moving_reason
            @rows.all? { |row| row.any? { |g| g.is_a?(Symbol) || g != 0 } } ? nil : 'a silent row'
          end

          def plan_describe_moving(p, terms)
            @rows.map { |row|
              row.each_with_index.reject { |g, _| g.is_a?(Numeric) && g == 0 }
                .map { |g, i| terms[i] * (g.is_a?(Symbol) ? p[@param_values.fetch(g)] : g) }.reduce(:+)
            }
          end

          # Call +c+ with the entries as they are now, for printing
          # (Session::Container).
          def print_setting_call(c, values)
            return nil unless c.name == :matrix && c.args[0].is_a?(Array) && c.args[0].all?(Array)
            cols = @rows[0].length
            c.dup.tap { |d|
              d.args = [c.args[0].each_with_index.map { |row, j|
                row.each_with_index.map { |was, i|
                  v = values[:"cell[#{j * cols + i}]/gain"]
                  v.nil? || (was.is_a?(Numeric) && (was - v).abs <= 1e-9 * [v.abs, 1.0].max) ? was : v
                }
              }, *c.args.drop(1)]
            }
          end

          private

          # Entry +i+ (along the rows): its number, the node that moves it, or
          # nil for a complex one.
          def cell_value(i)
            g = @rows[i / @rows[0].length][i % @rows[0].length]
            return @param_values[g] if g.is_a?(Symbol)
            g if g.real? && !@complex_nodes
          end

          def read_cell(i, node)
            j, k = i.divmod(@rows[0].length)
            name = :"m#{j + 1}_#{k + 1}"
            read_param(name, node)
            @rows = @rows.each_with_index.map { |row, r| r == j ? row.dup.tap { |x| x[k] = name }.freeze : row }.freeze
          end

          def setup(inputs, settings)
            @complex_nodes = settings.delete(:complex)
            @matrix = rows_of(settings.delete(:matrix))

            unless @matrix.all? { |row| row.length == inputs.length }
              raise ArgumentError, "The matrix needs one column per input (#{inputs.length}; got rows of #{@matrix.map(&:length).uniq.join(', ')})"
            end

            # Node entries become parameters named by position (m<row>_<column>)
            @rows = @matrix.map.with_index { |row, j|
              row.map.with_index { |g, i|
                if g.respond_to?(:sample)
                  name = :"m#{j + 1}_#{i + 1}"
                  add_param(name, g)
                  name
                elsif g.is_a?(Numeric)
                  g.is_a?(Complex) && g.imag == 0 ? g.real : g
                else
                  raise ArgumentError, "Matrix entries must be numbers or graph nodes (got #{g.inspect})"
                end
              }.freeze
            }.freeze
          end

          def output_channels
            @rows.length
          end

          def complex_gains?
            @complex_nodes || @rows.flatten.any? { |g| g.is_a?(Complex) }
          end

          def rows_of(matrix)
            rows = case matrix
                   when MB::Sound::ProcessingMatrix then matrix.to_a
                   when ::Matrix then matrix.to_a
                   when Numo::NArray
                     raise ArgumentError, 'A matrix NArray must be 2D' unless matrix.ndim == 2
                     matrix.to_a
                   when Array then matrix.map { |row| row.is_a?(Array) ? row : [row] }
                   else raise ArgumentError, "Give the matrix as an Array of rows, a Matrix, or a 2D NArray (got #{matrix.class})"
                   end
            raise ArgumentError, 'The matrix needs at least one row and column' if rows.empty? || rows.first.empty?
            rows
          end
        end
      end
    end
  end
end
