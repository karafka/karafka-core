# frozen_string_literal: true

describe_current do
  it "expect BaseError to inherit from StandardError" do
    assert_operator described_class::BaseError, :<, StandardError
  end

  it "expect each error class to inherit from BaseError" do
    [
      described_class::InvalidSettingNameError,
      described_class::InvalidRuleError,
      described_class::EventNotRegisteredError
    ].each do |klass|
      assert_operator klass, :<, described_class::BaseError
    end
  end

  it "expect no error class to inherit from ArgumentError" do
    [
      described_class::BaseError,
      described_class::InvalidSettingNameError,
      described_class::InvalidRuleError,
      described_class::EventNotRegisteredError
    ].each do |klass|
      refute_operator klass, :<=, ArgumentError
    end
  end
end
