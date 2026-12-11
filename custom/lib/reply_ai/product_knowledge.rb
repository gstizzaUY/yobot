class ReplyAi::ProductKnowledge
  def initialize(account:, product:, selected_documents: [])
    @account = account
    @product = product
    @selected_documents = Array(selected_documents)
  end

  def perform
    parents = ReplyAiPvDocument.where(account_id: @account.id, source_doc_id: nil, reference_id: reference_ids)
    product_docs = parents.where(level: 'product').count
    category_docs = parents.where(level: 'category').count
    global_docs = parents.where(level: 'global').count
    selected_levels = @selected_documents.map { |doc| doc['level'] || doc[:level] }.compact
    selected_reference_ids = @selected_documents.map { |doc| doc['reference_id'] || doc[:reference_id] }.compact.map(&:to_s)

    specific_selected = @selected_documents.any? do |doc|
      level = (doc['level'] || doc[:level]).to_s
      reference = (doc['reference_id'] || doc[:reference_id]).to_s
      %w[product category].include?(level) && reference_ids.include?(reference)
    end

    {
      product_doc_count: product_docs,
      category_doc_count: category_docs,
      global_doc_count: global_docs,
      selected_doc_count: @selected_documents.size,
      selected_levels: selected_levels,
      selected_reference_ids: selected_reference_ids,
      specific_available: product_docs.positive? || category_docs.positive?,
      specific_selected: specific_selected,
      retrieval_status: retrieval_status(product_docs, category_docs, specific_selected)
    }
  end

  private

  def reference_ids
    ids = []
    ids << @product.meli_item_id.to_s if @product&.meli_item_id.present?
    ids << @product.category_id.to_s if @product&.category_id.present?

    category = @product && MeliCategory.find_by(account_id: @account.id, meli_category_id: @product.category_id)
    while category&.parent_id.present?
      ids << category.parent_id.to_s
      category = MeliCategory.find_by(account_id: @account.id, meli_category_id: category.parent_id)
    end

    ids.uniq
  end

  def retrieval_status(product_docs, category_docs, specific_selected)
    product_selected = specific_selected && @selected_documents.any? { |doc| (doc['level'] || doc[:level]).to_s == 'product' }
    return 'found_product' if product_selected
    return 'found_category' if specific_selected
    return 'global_only' if @selected_documents.any?
    return 'product_docs_not_retrieved' if product_docs.positive?
    return 'category_docs_not_retrieved' if category_docs.positive?

    'no_specific_knowledge'
  end
end
