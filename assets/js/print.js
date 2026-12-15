// Print pages (spec audit follow-ups A6): what used to be inline `onclick` /
// `onchange` handlers, now allowed by the Content-Security-Policy (`script-src 'self'`).
//   <button data-print>                       prints the page
//   <select data-submit-on-change>            submits its form when changed

function fitBulletinsForPrint(pages) {
  // A4 minus the two 10 mm margins, with 1 mm for print rounding.
  const printableHeight = (297 - 20 - 1) * 96 / 25.4

  document.body.classList.add("measuring-bulletins")
  pages.forEach((page) => {
    let scale = 1
    page.style.removeProperty("--bulletin-print-scale")
    let height = page.getBoundingClientRect().height

    // Zoom can change wrapping and round each table row differently.
    for (let attempt = 0; height > printableHeight && attempt < 8; attempt++) {
      scale *= Math.min(printableHeight / height, 0.99)
      page.style.setProperty("--bulletin-print-scale", scale)
      height = page.getBoundingClientRect().height
    }
  })
  document.body.classList.remove("measuring-bulletins")
}

document.addEventListener("DOMContentLoaded", () => {
  const bulletins = document.querySelectorAll("[data-fit-bulletin]")
  if (bulletins.length && CSS.supports("zoom", "1")) {
    window.addEventListener("beforeprint", () => fitBulletinsForPrint(bulletins))
  }

  document.querySelectorAll("[data-print]").forEach((el) =>
    el.addEventListener("click", () => window.print()),
  )

  document.querySelectorAll("[data-submit-on-change]").forEach((el) =>
    el.addEventListener("change", () => el.form && el.form.submit()),
  )
})
