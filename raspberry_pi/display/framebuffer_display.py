from __future__ import annotations

from array import array
from dataclasses import dataclass
import os
from pathlib import Path
import struct
import sys
from typing import Optional
from PIL import Image

from .display_interface import DisplayInterface, DisplayUnavailableError, prepare_display_image

FBIOGET_VSCREENINFO = 0x4600
FBIOGET_FSCREENINFO = 0x4602


@dataclass(frozen=True)
class FramebufferInfo:
    width: int
    height: int
    bits_per_pixel: int
    line_length: int


def rgb_image_to_fb_bytes(
    image: Image.Image,
    bits_per_pixel: int = 16,
    line_length: Optional[int] = None,
) -> bytes:
    """Convert a PIL RGB image to Linux framebuffer pixel bytes (RGB565, RGB888, or BGRA32)."""
    rgb_image = image.convert("RGB")
    width, height = rgb_image.size
    bytes_per_pixel = bits_per_pixel // 8
    resolved_line_length = line_length or (width * bytes_per_pixel)
    row_padding = max(0, resolved_line_length - (width * bytes_per_pixel))

    raw_rgb = rgb_image.tobytes()

    if bits_per_pixel == 16:
        # Convert RGB888 to little-endian RGB565 without external dependencies.
        pixels = array("H")
        for idx in range(0, len(raw_rgb), 3):
            r = raw_rgb[idx]
            g = raw_rgb[idx + 1]
            b = raw_rgb[idx + 2]
            pixels.append(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3))
        if sys.byteorder != "little":
            pixels.byteswap()
        packed = pixels.tobytes()
        if row_padding == 0:
            return packed
        row_bytes = width * 2
        pad = b"\x00" * row_padding
        return b"".join(
            packed[row * row_bytes : (row + 1) * row_bytes] + pad
            for row in range(height)
        )

    if bits_per_pixel == 24:
        # Linux fbdev 24bpp typically stores BGR order.
        out = bytearray()
        pad = b"\x00" * row_padding
        row_stride = width * 3
        for y in range(height):
            base = y * row_stride
            for x in range(width):
                idx = base + x * 3
                out.extend((raw_rgb[idx + 2], raw_rgb[idx + 1], raw_rgb[idx]))
            if row_padding:
                out.extend(pad)
        return bytes(out)

    if bits_per_pixel == 32:
        # Standard Linux fbdev 32bpp is BGRA (XRGB8888 little-endian).
        rgba_image = Image.merge(
            "RGBA",
            (
                rgb_image.getchannel("B"),
                rgb_image.getchannel("G"),
                rgb_image.getchannel("R"),
                Image.new("L", rgb_image.size, 255),
            ),
        )
        packed = rgba_image.tobytes()
        if row_padding == 0:
            return packed
        row_bytes = width * 4
        pad = b"\x00" * row_padding
        return b"".join(
            packed[row * row_bytes : (row + 1) * row_bytes] + pad
            for row in range(height)
        )

    raise ValueError(f"Unsupported framebuffer bits_per_pixel: {bits_per_pixel}")


class FramebufferDisplay(DisplayInterface):
    """Linux framebuffer (/dev/fb*) display backend for Raspberry Pi LCD drivers."""

    def __init__(
        self,
        device_path: str | Path = "/dev/fb0",
        width: int = 320,
        height: int = 480,
        rotation: int = 90,
        bits_per_pixel: int = 16,
    ) -> None:
        if rotation not in (0, 90, 180, 270):
            raise ValueError(f"Unsupported rotation: {rotation}")
        self.device_path = Path(device_path)
        self._rotation = rotation
        self._width = width
        self._height = height
        self._bits_per_pixel = bits_per_pixel
        self._line_length = width * (bits_per_pixel // 8)
        self._verify_and_probe_device()

    def _verify_and_probe_device(self) -> None:
        if not self.device_path.exists():
            raise DisplayUnavailableError(
                f"Framebuffer device not found: {self.device_path}"
            )
        if not os.access(self.device_path, os.W_OK):
            raise DisplayUnavailableError(
                f"Framebuffer device is not writable: {self.device_path}"
            )
        probed = self._probe_fb_info()
        if probed is not None:
            self._width = probed.width
            self._height = probed.height
            self._bits_per_pixel = probed.bits_per_pixel
            self._line_length = probed.line_length

    def _probe_fb_info(self) -> Optional[FramebufferInfo]:
        try:
            import fcntl  # POSIX only

            with open(self.device_path, "rb+", buffering=0) as fb_file:
                vinfo = bytearray(160)
                fcntl.ioctl(fb_file, FBIOGET_VSCREENINFO, vinfo)
                xres, yres = struct.unpack_from("<II", vinfo, 0)
                bpp = struct.unpack_from("<I", vinfo, 24)[0]

                finfo = bytearray(68)
                fcntl.ioctl(fb_file, FBIOGET_FSCREENINFO, finfo)
                # fb_fix_screeninfo: id[16], smem_start (ulong), smem_len (u32), type(u32), type_aux(u32), visual(u32), xpanstep(u16), ypanstep(u16), ywrapstep(u16), pad(u16), line_length(u32)
                ulong_size = struct.calcsize("L")
                line_length_offset = 16 + ulong_size + 4 + 4 + 4 + 4 + 2 + 2 + 2 + 2
                line_length = struct.unpack_from("<I", finfo, line_length_offset)[0]
                if xres > 0 and yres > 0 and bpp in (16, 24, 32):
                    resolved_line_length = line_length or (xres * (bpp // 8))
                    return FramebufferInfo(
                        width=xres,
                        height=yres,
                        bits_per_pixel=bpp,
                        line_length=resolved_line_length,
                    )
        except OSError:
            # Device may be a mock file or non-ioctl environment; use configured defaults.
            return None
        return None

    @property
    def backend_name(self) -> str:
        return f"framebuffer:{self.device_path}"

    @property
    def width(self) -> int:
        return self._width

    @property
    def height(self) -> int:
        return self._height

    @property
    def rotation(self) -> int:
        return self._rotation

    @property
    def bits_per_pixel(self) -> int:
        return self._bits_per_pixel

    def show_image(self, image: Image.Image) -> None:
        rgb_image = prepare_display_image(
            image,
            target_width=self._width,
            target_height=self._height,
            rotation=self._rotation,
        )

        fb_bytes = rgb_image_to_fb_bytes(
            rgb_image,
            bits_per_pixel=self._bits_per_pixel,
            line_length=self._line_length,
        )
        try:
            with open(self.device_path, "r+b", buffering=0) as fb_file:
                fb_file.seek(0)
                fb_file.write(fb_bytes)
        except OSError as exc:
            raise DisplayUnavailableError(
                f"Failed to write to framebuffer {self.device_path}: {exc}"
            ) from exc

    def clear(self) -> None:
        blank = Image.new("RGB", (self._width, self._height), (255, 255, 255))
        fb_bytes = rgb_image_to_fb_bytes(
            blank,
            bits_per_pixel=self._bits_per_pixel,
            line_length=self._line_length,
        )
        try:
            with open(self.device_path, "r+b", buffering=0) as fb_file:
                fb_file.seek(0)
                fb_file.write(fb_bytes)
        except OSError as exc:
            raise DisplayUnavailableError(
                f"Failed to clear framebuffer {self.device_path}: {exc}"
            ) from exc
