require_relative '../../../../../support/setting_states_examples'

RSpec.describe('every declared setting, in every state a live number has') do
  include_examples 'every setting in every state', :contract, 0
end
