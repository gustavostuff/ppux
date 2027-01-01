local SpriteBankOverrideModal = require("ui.modals.sprite_bank_override_modal")

describe("sprite_bank_override_modal.lua", function()
  it("shows a bank spinner from 0 to maxBank and confirms the chosen value", function()
    local modal = SpriteBankOverrideModal.new()
    local chosen = nil

    local chosenPage = nil
    modal:show({
      initialBank = 2,
      initialPage = 1,
      maxBank = 7,
      onConfirm = function(bank, page)
        chosen = bank
        chosenPage = page
        return true
      end,
    })

    expect(modal:isVisible()).toBe(true)
    expect(modal.bankSpinner.min).toBe(0)
    expect(modal.bankSpinner.max).toBe(7)
    expect(modal:getBankIndex()).toBe(2)
    expect(modal:getPage()).toBe(1)
    expect(modal.pageButton.text).toBe("One")
    expect(modal.panel:getCell(1, 1).text).toBe("Bank")
    expect(modal.panel:getCell(1, 2).text).toBe("Page")

    modal.bankSpinner:adjust(1)
    modal:togglePage()
    expect(modal.pageButton.text).toBe("Two")
    expect(modal:handleKey("return")).toBe(true)
    expect(chosen).toBe(3)
    expect(chosenPage).toBe(2)
    expect(modal:isVisible()).toBe(false)
  end)

  it("clamps the spinner to the available bank range", function()
    local modal = SpriteBankOverrideModal.new()
    modal:show({
      initialBank = 9,
      maxBank = 3,
    })
    expect(modal:getBankIndex()).toBe(3)
    modal.bankSpinner:adjust(1)
    expect(modal:getBankIndex()).toBe(3)
    modal.bankSpinner:setValue(-4)
    expect(modal:getBankIndex()).toBe(0)
  end)
end)
