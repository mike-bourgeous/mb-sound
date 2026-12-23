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
      # (#by_steps=).
      class Region
        # What #compile makes, and what goes with it.
        COMPILED = %i[
          @members @member_set @holder @program @settings_seen @non_tee @described @boundaries @consumers @ringing @input_ops @replay_views
          @param_ops @folds @extras @frame_list @inputs @params @param_states @param_todo @ended @read @want @direct @via_shared
          @feeders @feed_inputs @started @kernel_stateful @pads
        ].freeze

        # Whether the next blocks run by the program with the steps.
        attr_writer :by_steps

        # False once #take_steps's program is old: the region changes, or is
        # another, or was asked to compile again.
        def steps_current? = @installed && !@disabled && !@recompile && !@other.nil? && @installation.settled?

        # True if a program for it can be made and will still fit.
        def settled? = @installed && !@disabled && !@recompile && @installation.settled?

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
          @by_steps = false
          use_steps(false)
          @other = region && COMPILED.map { |n| region.instance_variable_get(n) }
        end

        private

        # Goes over to the program with the steps (+on+), or to its own.
        def use_steps(on)
          return if on == @on_steps
          @on_steps = on
          was = COMPILED.map { |n| instance_variable_get(n) }
          COMPILED.each_with_index { |n, i| instance_variable_set(n, @other[i]) }
          @other = was
        end

        # Something the steps can't do: the holder goes on from Ruby.
        def drop_steps
          h = @holder
          @by_steps = false
          use_steps(false)
          @other = nil
          h.plan_dropped
        end
      end
    end
  end
end
