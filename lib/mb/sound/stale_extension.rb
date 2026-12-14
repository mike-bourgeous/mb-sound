module MB
  module Sound
    # Raised when Ruby asks a C extension for something it doesn't have
    # because the built library is older than the code loading it (an
    # ext/ change merged, the checkout not rebuilt): a clear load error
    # naming the extension and the command, never a silent fallback to
    # Ruby.  Before (2026-12-13), the MIDI bridge's hub died at load with
    # `undefined method 'freq_shift' for class FastFilter`.
    class StaleExtensionError < LoadError; end

    # Turns a C extension's missing method into a StaleExtensionError (see
    # there): each extension module's `.method(:name)` (how the kernel
    # registry and others take their C side) says which library is out of
    # date and how to rebuild it.  Costs nothing until a method is missing.
    module StaleExtension
      # The checkout or gem this file belongs to.
      ROOT = File.expand_path('../../..', __dir__)

      # (prepended to each extension module's singleton class)
      module Guard
        def method(name)
          super
        rescue NameError => e
          raise e unless e.name.to_s == name.to_s

          raise StaleExtensionError, StaleExtension.message(self, name)
        end
      end

      module_function

      # Guards +mods+ (extension modules; see Guard).
      def guard(*mods)
        mods.each { |m| m.singleton_class.prepend(Guard) unless m.singleton_class.include?(Guard) }
      end

      # The C extension modules loaded: MB::FastSound and MB::Sound::Fast*.
      def modules
        own = MB::Sound.constants.grep(/\AFast[A-Z]/).map { |c| MB::Sound.const_get(c) }
        [(MB::FastSound if defined?(MB::FastSound)), *own].compact.select { |m| m.is_a?(Module) }
      end

      # The message for module +mod+ lacking +name+: which library, whether
      # its sources are newer (in a checkout), and the command.
      def message(mod, name, root: ROOT, features: $LOADED_FEATURES)
        base = mod.name.to_s.split('::').last.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
        lib = features.find { |f| File.basename(f, '.*') == base && f.end_with?(".#{RbConfig::CONFIG['DLEXT']}") }
        rel = lib&.start_with?("#{root}/") ? lib.delete_prefix("#{root}/") : lib
        ext = lib && File.join(root, File.dirname(rel.to_s).sub(%r{\Alib/}, 'ext/'), base)
        newer = if lib && File.exist?(lib) && ext && File.directory?(ext)
                  built = File.mtime(lib)
                  Dir[File.join(ext, '**', '*')].select { |f| File.file?(f) && File.mtime(f) > built }.map { |f| f.delete_prefix("#{root}/") }
                end
        what = "#{mod.name} has no #{name}: its C extension (#{rel || base}) "
        if newer && !newer.empty?
          "#{what}is older than its sources (#{newer.first(3).join(', ')}#{newer.length > 3 ? ", #{newer.length - 3} more" : ''} changed since it was built): " \
            "run `bundle exec rake compile` in #{root}"
        elsif ext && File.directory?(ext)
          "#{what}was built from other sources than this checkout's Ruby expects: run `bundle exec rake compile` in #{root}"
        else
          "#{what}is older than the Ruby that loads it: rebuild it (`bundle exec rake compile` in the checkout, or reinstall the gem)"
        end
      end
    end
  end
end
