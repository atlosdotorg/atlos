#!/usr/bin/env python3

# This script is used to archive a page using Bellingcat's auto-archiver and Selenium.
# It also computes perceptual hashes of the extracted media.

import json
import mimetypes
import os
import re
import base64
import shutil
import subprocess
import sys
from time import sleep
from typing import Optional
from loguru import logger
import unicodecsv as csv
from perception import hashers
import click
import tempfile
from ipaddress import ip_address
from urllib.parse import urlparse
import requests
import hashlib
from selenium import webdriver
from selenium.common.exceptions import TimeoutException
from selenium.webdriver.chrome.options import Options as ChromeOptions
from selenium.webdriver.chrome.service import Service as ChromiumService
from selenium.webdriver.common.print_page_options import PrintOptions
from steps import adopt_orphans, kill_descendants, run_step

# How long each step may take, in seconds. `Platform.Workers.Archiver` stops us after 12 minutes, so these
# must add up to less than that.
DOWNLOAD_TIMEOUT = 120
SELENIUM_TIMEOUT = 120
AUTO_ARCHIVER_TIMEOUT = 300
HASHING_TIMEOUT = 120

# How long to wait for a page to load. After that, we capture whatever is there.
PAGE_LOAD_TIMEOUT = 45

# From https://github.com/bellingcat/auto-archiver/blob/dockerize/src/auto_archiver/utils/url.py#L3
is_telegram_private = re.compile(r"https:\/\/t\.me(\/c)\/(.+)\/(\d+)")
is_instagram = re.compile(r"https:\/\/www\.instagram\.com")
authwall_regexes = [is_telegram_private, is_instagram]


def is_likely_authwalled(url: str) -> bool:
    """Returns whether the given URL is likely to be behind an authentication wall."""
    return any(regex.match(url) for regex in authwall_regexes)


def is_public_host(url: str) -> bool:
    """Returns whether the URL's host is something other than this machine or a private address. The
    auto-archiver has the same rule."""
    host = urlparse(url).hostname
    try:
        return ip_address(host).is_global
    except ValueError:
        return bool(host) and host != "localhost"


def compute_checksum(path: str) -> str:
    """Computes the SHA256 checksum of the file at the given path."""
    with open(path, "rb") as infile:
        return hashlib.sha256(infile.read()).hexdigest()


def maybe_download_file(report, url: str) -> None:
    """Downloads the file at the given URL to a tempfile, and reports its name. Reports nothing for web pages."""

    resp = requests.get(url, allow_redirects=True, timeout=10)
    if resp.status_code != 200:
        return

    content_type = resp.headers.get("content-type")

    if content_type is None or content_type.startswith("text/html"):
        return

    suffix = mimetypes.guess_extension(content_type) or ".bin"

    output = f"file{suffix}"
    with open(output, "wb") as outfile:
        outfile.write(resp.content)

    report(output)


def find_json_objects(s):
    """Finds all JSON objects in a string. Returns a list of JSON objects. We use this instead of json.loads() because
    the Bellingcat auto-archiver doesn't strictly adhere to providing JSON output."""

    json_objects = []
    json_start_positions = [m.start() for m in re.finditer(r"\{", s)]

    for start_pos in json_start_positions:
        try:
            json_obj, end_pos = json.JSONDecoder().raw_decode(s, start_pos)
            json_objects.append(json_obj)
        except json.JSONDecodeError:
            continue

    return json_objects


def archive_page_using_selenium(report, url: str) -> None:
    """Archives the given URL using Selenium. Reports what we have after each capture, since long pages can
    fail to print or to fit in a screenshot."""

    # Setup driver
    options = ChromeOptions()

    # At a glance, disabling "sandboxing" sounds scary. But don't worry (too much). This is a
    # requirement since we're running Chromium within a Docker container; to get Chromium
    # sandboxing to work, we'd need to change the seccomp policy that the Docker container is
    # running under. We have some protections in place to mitigate some of the fallout of an
    # attacker finding a Chromium exploit and using it on us (e.g., cleaning the environment
    # to remove sensitive variables), but this is — to an extent — an acceptable risk
    # (given the complexity tradeoff).
    options.add_argument("--no-sandbox")
    options.add_argument("--disable-gpu")
    options.add_argument("--disable-dev-shm-usage")
    options.add_argument("--headless")
    options.binary_location = '/usr/bin/chromium'
    
    # Set up the Service object with the path to chromedriver
    service = ChromiumService('/usr/bin/chromedriver')

    # Initialize the Chrome WebDriver
    driver = webdriver.Chrome(service=service, options=options)
    driver.set_window_size(1600, 1200)
    driver.set_page_load_timeout(PAGE_LOAD_TIMEOUT)

    # Load the page
    try:
        driver.get(url)
    except TimeoutException:
        logger.warning("The page is still loading; capturing it as it is")
    driver.implicitly_wait(5)

    # Wait for a bit
    sleep(5)

    # If there is an element with `aria-label="Close"` and `role="button"`, click it
    try:
        close_button = driver.find_element(
            "xpath", '//*[@aria-label="Close" and @role="button"]'
        )
        close_button.click()
        sleep(1)
    except Exception:
        logger.debug("No close button found")

    # Press the escape key, just in case
    driver.find_element("tag name", "body").send_keys("\ue00c")
    sleep(1)

    # Save page data
    title = driver.title
    body_text = driver.find_element("tag name", "body").text

    driver.get_screenshot_as_file("viewport.png")

    result = dict(
        data=dict(title=title, text=body_text),
        screenshots=[dict(file="viewport.png", kind="viewport")],
        pdf=None,
    )
    report(result)

    # Get a full page screenshot
    driver.execute_script("window.scrollTo(0, 0);")
    total_width = driver.execute_script("return document.body.offsetWidth")
    total_height = driver.execute_script("return document.body.parentNode.scrollHeight")

    try:
        driver.set_window_size(total_width, total_height)
        if not driver.save_screenshot("fullpage.png"):
            raise RuntimeError("could not write the screenshot")
        result["screenshots"].append(dict(file="fullpage.png", kind="fullpage"))
        report(result)
    except Exception as e:
        logger.error(f"Failed to take a full page screenshot: {e}")

    # Get a PDF
    print_options = PrintOptions()
    print_options.page_height = total_height / 20
    print_options.page_width = total_width / 50
    pdf_base64 = driver.print_page(print_options=print_options)
    with open("page.pdf", "wb") as outfile:
        outfile.write(base64.b64decode(pdf_base64))
    result["pdf"] = "page.pdf"
    report(result)


def archive_using_auto_archiver(report, url: str, config: str) -> None:
    """Archives the given URL using the Bellingcat auto-archiver."""

    if not os.path.exists(config):
        raise RuntimeError("auto archiver config not found")

    os.mkdir("auto_archiver")

    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "run_auto_archiver.py")
    subprocess.run(
        [
            sys.executable,
            script,
            "--config",
            config,
            f"--cli_feeder.urls={url}",
        ],
        check=True,
    )  # NOTE: URL is UNTRUSTED. Do NOT put it in a shell command.

    # Find all the output files
    files = [os.path.join("auto_archiver", p) for p in os.listdir("auto_archiver")]
    if files:
        report(dict(metadata=[], files=files))

    # Read the metadata from the database. It doesn't exist if auto-archiver hit an unexpected error.
    with open("db.csv", "rb") as infile:
        reader = csv.DictReader(infile)
        data = list(reader)[0].get("metadata")

    report(dict(metadata=find_json_objects(data), files=files))


def generate_perceptual_hashes(path: str) -> dict:
    """Generates a perceptual hash for the given file."""

    try:
        mime_type = mimetypes.guess_type(path)[0]

        if mime_type.startswith("image/") and not mime_type.startswith("image/svg"):
            hasher = hashers.PHash()
            perceptual_hash = hasher.compute(path)
            return [dict(kind="phash", hash=perceptual_hash)]
        elif mime_type.startswith("video/"):
            perceptual_hash_l1 = hashers.TMKL1().compute(path)
            return [
                dict(kind="tmkl1", hash=perceptual_hash_l1),
            ]
    except Exception as e:
        logger.error(f"Failed to generate perceptual hash.")
    return []


def hash_files(report, paths: list) -> None:
    """Reports the perceptual hashes of the given files, by path."""

    hashes = {}
    for path in paths:
        hashes[path] = generate_perceptual_hashes(path)
        report(hashes)


class Archive:
    """The output folder. Everything in it is usable at any time, even if we're stopped halfway."""

    def __init__(self, out: str, url: Optional[str]):
        self.out = out
        self.artifacts = []
        self.metadata = dict(
            page_info=None,
            content_info=None,
            crawl_successful=None if url is None else False,
            auto_archive_successful=None if url is None else False,
            is_likely_authwalled=url is not None and is_likely_authwalled(url),
        )

    def add(self, path: str, kind: str) -> None:
        name = os.path.basename(path)
        destination = os.path.join(self.out, name)
        if os.path.abspath(path) != destination:
            shutil.copyfile(path, destination)
        self.artifacts.append(
            dict(kind=kind, file=name, sha256=compute_checksum(destination), perceptual_hashes=[])
        )

    def save(self) -> None:
        path = os.path.join(self.out, "metadata.json")
        with open(path + ".tmp", "w") as outfile:
            json.dump(dict(artifacts=self.artifacts, **self.metadata), outfile)
        os.replace(path + ".tmp", path)

    def add_perceptual_hashes(self) -> None:
        # We don't hash screenshots and PDFs
        artifacts = {
            os.path.join(self.out, a["file"]): a
            for a in self.artifacts
            if a["kind"] in ("file", "media", "direct_file")
        }
        hashes = run_step("perceptual hashes", HASHING_TIMEOUT, hash_files, list(artifacts))
        for path, value in (hashes or {}).items():
            artifacts[path]["perceptual_hashes"] = value


@click.command()
@click.option("--url", type=str)
@click.option("--file", type=click.Path())
@click.option("--out", type=click.Path())
@click.option("--auto-archiver-config", type=click.Path())
def run(url, file, out, auto_archiver_config):
    """Archive the given URL."""

    if url is not None and not is_public_host(url):
        raise click.BadParameter("this address isn't public", param_hint="--url")

    if out is None:
        out = os.path.join(os.getcwd(), "out")
        logger.info(f"Output directory not specified, using {out}")

    # Make sure the paths are absolute, since we'll be changing directories
    auto_archiver_config = os.path.abspath(auto_archiver_config or "auto_archiver_config.yaml")
    out = os.path.abspath(out)
    if file is not None:
        file = os.path.abspath(file)

    os.makedirs(out, exist_ok=True)

    adopt_orphans()

    try:
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as t:
            os.chdir(t)
            # So that whatever Chrome and others leave behind is deleted too
            os.environ["TMPDIR"] = t
            archive = Archive(out, url)

            # First, archive the file, if given
            if file is not None:
                logger.info("Archiving the file...")
                archive.add(file, kind="file")
                archive.save()

            # Then, archive the URL, if given
            if url is not None:
                logger.info("Archiving the page using Selenium...")
                page = run_step("Selenium", SELENIUM_TIMEOUT, archive_page_using_selenium, url)
                if page is not None:
                    for screenshot in page["screenshots"]:
                        archive.add(screenshot["file"], kind=screenshot["kind"])
                    if page["pdf"] is not None:
                        archive.add(page["pdf"], kind="pdf")
                    archive.metadata.update(page_info=page["data"], crawl_successful=True)
                archive.save()

                logger.info("Archiving the page using the Bellingcat auto-archiver...")
                media = run_step(
                    "auto-archiver",
                    AUTO_ARCHIVER_TIMEOUT,
                    archive_using_auto_archiver,
                    url,
                    auto_archiver_config,
                )
                if media is not None:
                    for path in media["files"]:
                        archive.add(path, kind="media")
                    archive.metadata.update(
                        content_info=media["metadata"], auto_archive_successful=True
                    )
                archive.save()

                # Archive the file directly, if the URL isn't a web page
                logger.info("Archiving the data directly...")
                direct = run_step("direct download", DOWNLOAD_TIMEOUT, maybe_download_file, url)
                if direct is not None:
                    archive.add(direct, kind="direct_file")
                archive.save()

            logger.info("Generating perceptual hashes...")
            archive.add_perceptual_hashes()
            archive.save()

            logger.success("Processing complete")
    finally:
        kill_descendants()


if __name__ == "__main__":
    run()
