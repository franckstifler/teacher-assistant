// « Saisie rapide »: Entrée in the name box jumps to the first pupil's first cell;
// Entrée/Tab in a cell goes to the next cell of the row, and Entrée on the last one
// clears the name box and puts the cursor back there for the next pupil.
// ↑/↓ move to the same column on the row above/below.
const cellsOf = (row) => Array.from(row.querySelectorAll("[data-qe-cell]:not([disabled])"))

const focusCell = (cell) => {
  if (!cell) return false
  cell.focus()
  cell.select()
  return true
}

export const QuickEntry = {
  mounted() {
    this.onKey = (e) => {
      const target = e.target

      if (target.id === "quick-entry-search" && e.key === "Enter") {
        e.preventDefault()
        const row = this.el.querySelector("[data-qe-row]")
        if (row) focusCell(cellsOf(row)[0])
        return
      }

      if (!target.matches("[data-qe-cell]")) return
      const row = target.closest("[data-qe-row]")
      const cells = cellsOf(row)
      const index = cells.indexOf(target)

      if (e.key === "Enter" || (e.key === "Tab" && !e.shiftKey)) {
        if (focusCell(cells[index + 1])) {
          e.preventDefault()
        } else if (e.key === "Enter") {
          e.preventDefault()
          const search = this.el.querySelector("#quick-entry-search")
          if (search) {
            search.focus()
            if (search.value !== "") {
              search.value = ""
              search.dispatchEvent(new Event("input", {bubbles: true}))
            }
          }
        }
      } else if (e.key === "ArrowDown" || e.key === "ArrowUp") {
        let next = e.key === "ArrowDown" ? row.nextElementSibling : row.previousElementSibling
        while (next && !next.matches("[data-qe-row]")) {
          next = e.key === "ArrowDown" ? next.nextElementSibling : next.previousElementSibling
        }
        if (next && focusCell(cellsOf(next)[index])) e.preventDefault()
      }
    }

    this.el.addEventListener("keydown", this.onKey)
    // A refused value: the server sends the cursor back to its cell.
    this.handleEvent("qe-focus", ({id}) => focusCell(document.getElementById(id)))
  },

  destroyed() {
    this.el.removeEventListener("keydown", this.onKey)
  },
}
