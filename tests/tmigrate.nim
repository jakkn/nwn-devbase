import std/unittest
import ../tools/migrate

suite "migrate":
  test "type renames are anchored on the type key":
    check "{type: cexostr, value: x}".renameType("cexostr", "cexostring") == "{type: cexostring, value: x}"
    check "  - {a: 1, type: cexolocstr}".renameType("cexolocstr", "cexolocstring") == "  - {a: 1, type: cexolocstring}"
    check "  type: cexostr".renameType("cexostr", "cexostring") == "  type: cexostring"
    check "{type: cexostring}".renameType("cexostr", "cexostring") == "{type: cexostring}"
    let inValue = "{type: cexostring, value: \"see type: cexostr, ok\"}"
    check inValue.renameType("cexostr", "cexostring") == inValue
    check "name: type: cexostr".renameType("cexostr", "cexostring") == "name: type: cexostr"
