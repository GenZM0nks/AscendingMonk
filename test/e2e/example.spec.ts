import { test, expect } from "@playwright/test";

test("can log in user", async ({ page }) => {
  await page.goto("/login");
  await expect(page).toHaveTitle("Login · ¿Who Knows?");

  let headerLinks = page.getByRole("banner").getByRole("link");
  await expect(headerLinks).toHaveText(["¿Who Knows?", "Log in", "Register", "Weather"]);

  const mainNavLinks = page.getByRole("navigation", { name: "Main" }).getByRole("link");
  await expect(mainNavLinks).toHaveText(["Weather"]);

  await page.locator('input[name="username"]').fill(process.env.TEST_USERNAME!);
  await page.locator('input[name="password"]').fill(process.env.TEST_PASSWORD!);
  await page.getByRole("button", { name: "Log in" }).click();
  await expect(page).toHaveURL("/");

  headerLinks = page.getByRole("banner").getByRole("link");
  await expect(headerLinks).toHaveText(["¿Who Knows?", "Log out", "Weather"]);
  await expect(mainNavLinks).toHaveText(["Weather"]);
});

test("can search", async ({ page }) => {
  await page.goto("/");
  await expect(page).toHaveTitle("Search · ¿Who Knows?");

  const main = page.getByRole("main");
  await main.getByRole("textbox").fill("Fortran");
  await main.getByRole("button", { name: "Search" }).click();

  const firstResult = main.locator("#results a.search-result-title").first();
  await expect(firstResult).toContainText("Fortran");
});
