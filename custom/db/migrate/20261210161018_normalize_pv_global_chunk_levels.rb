class NormalizePvGlobalChunkLevels < ActiveRecord::Migration[7.2]
  def up
    ReplyAiPvDocument.where(reference_id: 'global')
                     .where.not(level: 'global')
                     .find_each { |doc| doc.update_columns(level: 'global') }
  end

  def down; end
end
