"""面向 Apple Silicon / 统一内存的性能档位与资源治理参数。

普通用户不必手猜分段页数或线程数，只需按当前使用场景选择档位：
- ``quiet``（省心后台，默认）：降优先级、限线程与显存预算，保证厚书转换期间 macOS 桌面流畅。
- ``balanced``（均衡）：兼顾速度与系统响应。
- ``turbo``（全速）：离开电脑时满速跑，但仍保留段边界内存巡检防止 OOM。
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from dataclasses import dataclass
from enum import StrEnum


class PerformanceMode(StrEnum):
    QUIET = "quiet"
    BALANCED = "balanced"
    TURBO = "turbo"


@dataclass(frozen=True, slots=True)
class PerformanceProfile:
    mode: PerformanceMode
    segment_pages: int
    processing_window_size: int
    virtual_vram_gb: int
    cpu_threads: int | None
    niceness: int
    rss_recycle_mb: int

    def server_env(self, base_env: Mapping[str, str]) -> dict[str, str]:
        """构造传递给 MinerU 服务和子进程的资源治理环境变量（不覆盖用户显式设置的同名变量）。"""

        env = dict(base_env)
        defaults: dict[str, str] = {
            "MINERU_PROCESSING_WINDOW_SIZE": str(self.processing_window_size),
            "MINERU_VIRTUAL_VRAM_SIZE": str(self.virtual_vram_gb),
            "MINERU_API_TASK_RETENTION_SECONDS": "30",
            "MINERU_API_TASK_CLEANUP_INTERVAL_SECONDS": "15",
            "MINERU_API_MAX_CONCURRENT_REQUESTS": "1",
            "MINERU_API_ENABLE_FASTAPI_DOCS": "0",
        }
        if self.cpu_threads is not None:
            threads = str(self.cpu_threads)
            defaults.update(
                {
                    "OMP_NUM_THREADS": threads,
                    "OPENBLAS_NUM_THREADS": threads,
                    "MKL_NUM_THREADS": threads,
                    "VECLIB_MAXIMUM_THREADS": threads,
                    "NUMEXPR_NUM_THREADS": threads,
                }
            )
        for key, value in defaults.items():
            env.setdefault(key, value)
        return env

    def describe(self) -> str:
        threads = f"{self.cpu_threads} 线程" if self.cpu_threads is not None else "不限线程"
        recycle = f"{self.rss_recycle_mb} MB" if self.rss_recycle_mb > 0 else "关闭"
        return (
            f"{self.mode.value}（每段 {self.segment_pages} 页，"
            f"虚拟显存上限 {self.virtual_vram_gb} GiB，{threads}，"
            f"nice +{self.niceness}，内存回收阈值 {recycle}）"
        )


def detect_memory_gb() -> float:
    """探测本机物理内存（GiB）；探测失败时保守按 16 GiB 估算。"""

    try:
        page_size = os.sysconf("SC_PAGE_SIZE")
        pages = os.sysconf("SC_PHYS_PAGES")
        if page_size > 0 and pages > 0:
            return (page_size * pages) / (1024**3)
    except (AttributeError, OSError, ValueError):
        pass
    return 16.0


def detect_cpu_count() -> int:
    return max(1, os.cpu_count() or 4)


def build_profile(
    mode: PerformanceMode = PerformanceMode.QUIET,
    *,
    total_ram_gb: float | None = None,
    cpu_count: int | None = None,
) -> PerformanceProfile:
    """根据本机内存与核心数生成适配的默认性能档位。"""

    ram = max(8.0, total_ram_gb if total_ram_gb is not None else detect_memory_gb())
    cpus = max(2, cpu_count if cpu_count is not None else detect_cpu_count())

    if mode is PerformanceMode.QUIET:
        vram = max(3, min(8, round(ram * 0.25)))
        threads = min(4, max(2, cpus // 2))
        recycle_mb = max(3500, min(14000, int(ram * 1024 * 0.42)))
        return PerformanceProfile(
            mode=mode,
            segment_pages=8,
            processing_window_size=8,
            virtual_vram_gb=vram,
            cpu_threads=threads,
            niceness=10,
            rss_recycle_mb=recycle_mb,
        )

    if mode is PerformanceMode.BALANCED:
        vram = max(4, min(12, round(ram * 0.375)))
        threads = min(6, max(2, (cpus * 3) // 5))
        recycle_mb = max(4500, min(18000, int(ram * 1024 * 0.52)))
        return PerformanceProfile(
            mode=mode,
            segment_pages=12,
            processing_window_size=12,
            virtual_vram_gb=vram,
            cpu_threads=threads,
            niceness=5,
            rss_recycle_mb=recycle_mb,
        )

    vram = max(6, min(16, round(ram * 0.5)))
    recycle_mb = max(5500, min(24000, int(ram * 1024 * 0.62)))
    return PerformanceProfile(
        mode=mode,
        segment_pages=16,
        processing_window_size=16,
        virtual_vram_gb=vram,
        cpu_threads=None,
        niceness=0,
        rss_recycle_mb=recycle_mb,
    )
