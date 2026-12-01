# Job emails that aren't a rejection or an interview invite (receipts, replies, threads) are filed under
# their role for context instead of waiting in the Inbox. thread_key (the Gmail thread id, encrypted and
# searchable) lets replies follow their thread to the same role.
Sequel.migration do
  up do
    add_column :email_matches, :thread_key, String, text: true
    alter_table(:email_matches) do
      drop_constraint :valid_category
      drop_constraint :valid_status
      add_constraint(:valid_category, category: %w[rejected moving_on context])
      add_constraint(:valid_status, status: %w[pending approved dismissed filed])
    end
    # Dismissed "moving on" suggestions were mostly thread replies: keep them as context on their role.
    from(:email_matches).where(category: "moving_on", status: "dismissed").exclude(application_id: nil)
                        .update(category: "context", status: "filed")
  end
end
