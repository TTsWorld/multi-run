const demo = document.querySelector(".demo");

if (demo) {
  const controls = demo.querySelectorAll("button[data-profile]");

  for (const control of controls) {
    control.addEventListener("click", () => {
      for (const item of controls) {
        item.setAttribute("aria-pressed", String(item.dataset.profile === control.dataset.profile));
      }
    });
  }
}
