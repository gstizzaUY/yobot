class MeliQuestion < ApplicationRecord
  self.primary_key = 'question_id'

  belongs_to :account
end
