# The file for a resume version (PDF or Word), kept apart from resumes so listing versions doesn't load files.
Sequel.migration do
  change do
    create_table(:resume_files) do
      foreign_key :resume_id, :resumes, type: :Bignum, primary_key: true, on_delete: :cascade
      foreign_key :account_id, :accounts, type: :Bignum, null: false, on_delete: :cascade, index: true
      String :name, text: true, null: false # encrypted
      String :data, text: true, null: false # encrypted, base64
    end
  end
end
