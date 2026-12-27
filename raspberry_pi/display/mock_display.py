from __future__ import annotations

from pathlib import Path
from typing import Optional
from PIL import Image

from .display_interface import DisplayInterface, prepare_display_image


class MockDisplay(DisplayInterface):
    """In-memory and optional PNG-file display backend for testing and macOS development."""

    def __init__(
        self,
        width: int = 320,
        height: int = 480,
        rotation: int = 90,
        output_path: Optional[str | Path] = None,
    ) -> None:
        if rotation not in (0, 90, 180, 270):
            raise ValueError(f"Unsupported rotation: {rotation}")
        self._width = width
        self._height = height
        self._rotation = rotation
        self.output_path = Path(output_path) if output_path else None
        self.last_image: Optional[Image.Image] = None
        self.render_count: int = 0
        self.cleared: bool = False

    @property
    def backend_name(self) -> str:
        return "mock"

    @property
    def width(self) -> int:
        return self._width

    @property
    def height(self) -> int:
        return self._height

    @property
    def rotation(self) -> int:
        return self._rotation

    def show_image(self, image: Image.Image) -> None:
        rgb_image = prepare_display_image(
            image,
            target_width=self._width,
            target_height=self._height,
            rotation=self._rotation,
        )
        self.last_image = rgb_image.copy()
        self.render_count += 1
        self.cleared = False
        if self.output_path is not None:
            self.output_path.parent.mkdir(parents=True, exist_ok=True)
            self.last_image.save(self.output_path, format="PNG")

    def clear(self) -> None:
        blank = Image.new("RGB", (self._width, self._height), (255, 255, 255))
        self.last_image = blank
        self.cleared = True
        if self.output_path is not None:
            self.output_path.parent.mkdir(parents=True, exist_ok=True)
            blank.save(self.output_path, format="PNG")
