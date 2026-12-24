require_relative '../../../../../support/setting_ends_examples'

RSpec.describe('every declared setting at its ends, a number and its knob') do
  include_examples 'every setting at its ends', :contract, 0
end
