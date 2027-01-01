require "test_helper"

class Import::MoneyForwardImportFlowTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @import = @user.family.imports.create!(type: "MoneyForwardImport")
  end

  test "the new import dialog offers MoneyForward ME" do
    get new_import_url

    assert_response :success
    assert_select "form[action*='MoneyForwardImport']"
  end

  test "upload takes several files at once" do
    get import_upload_url(@import)

    assert_response :success
    assert_select "input[type=file][multiple][name='import[files][]']"
  end

  test "goes from the upload to the summary" do
    get import_configuration_url(@import)
    assert_redirected_to import_upload_url(@import)

    upload "money_forward_2025.csv", "money_forward_2026.csv"
    assert_redirected_to import_clean_url(@import)
    assert_equal 8, @import.reload.rows_count

    get import_configuration_url(@import)
    assert_redirected_to import_clean_url(@import)
    get import_clean_url(@import)
    assert_response :success

    get import_confirm_url(@import, step: 2)
    assert_response :success
    assert_select "option", text: "Credit Card (new account)"

    get import_url(@import)
    assert_response :success
    assert_match I18n.t("imports.ready.money_forward_balances_title").delete("'"), response.body.gsub("&#39;", "")
  end

  test "explains a missing or wrong file" do
    patch import_upload_url(@import), params: { import: { files: [ "" ] } }
    assert_response :unprocessable_entity

    upload "transactions.csv"
    assert_response :unprocessable_entity
    assert_match "missing the columns", response.body
    assert_not @import.reload.uploaded?
  end

  private
    def upload(*names)
      files = names.map { |name| fixture_file_upload("imports/#{name}", "text/csv") }
      patch import_upload_url(@import), params: { import: { files: files } }
    end
end
