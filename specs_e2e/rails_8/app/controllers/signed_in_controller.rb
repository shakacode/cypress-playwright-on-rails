# Shows who is signed in to each Devise scope, for the forceLogin end-to-end specs.
class SignedInController < ApplicationController
  def show
    render html: "user: #{current_user&.email || 'none'}, admin: #{current_admin&.email || 'none'}"
  end
end
