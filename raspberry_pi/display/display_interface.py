from __future__ import annotations

from abc import ABC, abstractmethod
import logging
from PIL import Image


logger = logging.getLogger("conditionmonitor.nametag.display")


class DisplayError(RuntimeError):
    """Base error for display backends."""


class DisplayUnavailableError(DisplayError):
    """Raised when the physical display device is missing or inaccessible."""


def resolve_effective_rotation(
    image_size: tuple[int, int],
    target_width: int,
    target_height: int,
    rotation: int,
) -> int:
    """Resolve rotation angle so landscape 480x320 images never squash onto portrait panels."""
    if rotation not in (0, 90, 180, 270):
        raise ValueError(f"Unsupported rotation: {rotation}")
    img_w, img_h = image_size
    is_img_landscape = img_w > img_h
    is_target_portrait = target_width < target_height
    is_img_portrait = img_h > img_w
    is_target_landscape = target_width > target_height

    if ((is_img_landscape and is_target_portrait) or (is_img_portrait and is_target_landscape)) and rotation in (0, 180):
        fallback_rotation = (rotation + 90) % 360
        logger.warning(
            "Display target (%dx%d) and rendered image (%dx%d) orientations differ with rotation=%d; "
            "applying rotation=%d to preserve aspect ratio.",
            target_width,
            target_height,
            img_w,
            img_h,
            rotation,
            fallback_rotation,
        )
        return fallback_rotation
    return rotation


def prepare_display_image(
    image: Image.Image,
    target_width: int,
    target_height: int,
    rotation: int,
) -> Image.Image:
    """Convert image to RGB, rotate for panel orientation, and match target dimensions."""
    rgb_image = image.convert("RGB")
    effective_rotation = resolve_effective_rotation(
        rgb_image.size,
        target_width=target_width,
        target_height=target_height,
        rotation=rotation,
    )
    if effective_rotation != 0:
        rgb_image = rgb_image.rotate(effective_rotation, expand=True)
    if rgb_image.size != (target_width, target_height):
        rgb_image = rgb_image.resize((target_width, target_height), Image.Resampling.BILINEAR)
    return rgb_image


class DisplayInterface(ABC):
    """Abstract interface decoupling HTTP server / renderer from physical display hardware."""

    @property
    @abstractmethod
    def backend_name(self) -> str:
        """Human-readable backend identifier."""

    @property
    @abstractmethod
    def width(self) -> int:
        """Target display width in pixels."""

    @property
    @abstractmethod
    def height(self) -> int:
        """Target display height in pixels."""

    @property
    @abstractmethod
    def rotation(self) -> int:
        """Configured rotation in degrees (0, 90, 180, 270)."""

    @abstractmethod
    def show_image(self, image: Image.Image) -> None:
        """Present a PIL RGB image on the display."""

    @abstractmethod
    def clear(self) -> None:
        """Clear the display to a neutral background."""

    def close(self) -> None:
        """Release any hardware resources if held."""
        return None
