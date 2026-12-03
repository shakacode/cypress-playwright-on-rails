Rails.application.routes.draw do
  resources :posts
  # Two Devise scopes on one model, so the forceLogin specs can show the scope option at work.
  devise_for :users, skip: :all
  devise_for :admins, class_name: 'User', skip: :all
  get 'signed_in' => 'signed_in#show'
  get 'server_diagnostics/puma_stats' => 'server_diagnostics#puma_stats'
  root 'posts#index'
  # For details on the DSL available within this file, see http://guides.rubyonrails.org/routing.html
end
