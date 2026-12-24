const names = ["meta[property='og:image:secure_url']", "meta[property='og:image']", "meta[name='og:image']",
               "meta[name='twitter:image']", "meta[property='twitter:image']"];
for (const name of names) {
    const value = document.querySelector(name)?.getAttribute("content");
    if (value && value.trim()) {
        try { return new URL(value.trim(), document.location.href).href; } catch (error) { }
    }
}
return null;
