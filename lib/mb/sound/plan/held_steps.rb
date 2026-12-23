module MB
  module Sound
    module Plan
      # A region with what a container holds as steps of its program (the
      # containers trial: Session::Container::Fused, for a voice).
      #
      # Such a region has two programs of the same nodes: its own, for which a
      # knob reader is a param asked in Ruby, and one in which that reader is
      # what its holder describes there (the sources of the holder's list, in
      # its order, and their cables: #node_here, #steps_first).  Node state is
      # in the nodes, so either can run any block; the holder says which
      # (#by_plan?).
      class Region
        # What #compile makes, and what goes with it.
        COMPILED = %i[
          @members @member_set @holder @program @settings_seen @non_tee @described @boundaries @consumers @ringing @input_ops @replay_views
          @param_ops @folds @extras @frame_list @inputs @params @param_states @param_todo @ended @read @want @direct @via_shared
          @feeders @feed_inputs @started @kernel_stateful @pads
        ].freeze

        # Counts the recompiles asked for: steps compiled before one are old.
        attr_reader :recompiles

        # A region of the same nodes and +nodes+ with +holder+'s steps in it,
        # compiled, for #take_steps; or nil if it can't be.  Nothing of this
        # region changes.
        def with_steps(holder, nodes)
          r = Region.new(@installation, @root, @members + nodes)
          r.instance_variable_set(:@holder, holder)
          r.instance_variable_set(:@types, @types.dup)
          prog = r.compile(start: false) or return nil
          prog.signature if @installation.engine == :c
          r
        end

        # Has the program of +region+ (#with_steps), or none (nil), beside its
        # own.
        def take_steps(region)
          use_steps(false) if @holder
          @other = region && COMPILED.map { |n| region.instance_variable_get(n) }
        end

        private

        def by_steps? = (@holder || @other[COMPILED.index(:@holder)]).by_plan?

        # Goes over to the program with the steps (+on+), or to its own.
        def use_steps(on)
          return if on == !@holder.nil?
          was = COMPILED.map { |n| instance_variable_get(n) }
          COMPILED.each_with_index { |n, i| instance_variable_set(n, @other[i]) }
          @other = was
        end

        # Something the steps can't do: the holder goes on from Ruby.
        def drop_steps
          h = @holder
          use_steps(false)
          @other = nil
          h.plan_dropped
        end
      end
    end
  end
end
