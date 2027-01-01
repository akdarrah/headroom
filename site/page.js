// Where the download lives. Empty until there is a build that Apple has checked.
const download = "";
for (const a of document.querySelectorAll("[data-get]")) {
  if (download) a.href = download;
  else if (!a.classList.contains("small")) { a.textContent = "Coming soon for Mac"; a.setAttribute("aria-disabled", "true"); a.removeAttribute("href"); }
}
document.documentElement.classList.add("js");
const scale = document.getElementById("scale");
new IntersectionObserver((seen, me) => { if (seen[0].isIntersecting) { scale.classList.add("seen"); me.disconnect(); } }, { threshold: .4 }).observe(scale);
