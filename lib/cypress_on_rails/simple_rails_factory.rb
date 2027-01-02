require 'cypress_on_rails/profiler'

module CypressOnRails
  module SimpleRailsFactory
    def self.create(type, *params)
      params = [{}] if params.empty?
      model = type.camelize.constantize # raises before anything but a name can become the timing's name
      Profiler.measure(:factory, "create #{type}") { model.create!(*params) }
    end

    def self.create_list(type, amount, *params)
      amount.to_i.times do
        create(type, *params)
      end
    end

    # to be API compatible with factorybot
    def self.definition_file_paths=(*); end
    def self.reload; end
  end
end
