require_relative '../../../../../support/setting_pairs_examples'

RSpec.describe('two settings of a sound turned, whatever each says') do
  include_examples 'pairs of settings', :filters, 1
end
