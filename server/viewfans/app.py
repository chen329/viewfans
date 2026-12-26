import os
import shutil
import tempfile
import zipfile
from pathlib import Path

from fastapi import Cookie, Depends, FastAPI, File, Form, Header, HTTPException, Query, Response, UploadFile
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from starlette.background import BackgroundTask
from pydantic import BaseModel

from . import config, db, storage

app = FastAPI(title="View Fans")

_init = db.connect()
db.init(_init)
_init.close()


def conn():
    c = db.connect()
    try:
        yield c
    finally:
        c.close()


COOKIE = "vf_token"


def auth(authorization: str | None = Header(default=None), vf_token: str | None = Cookie(default=None),
         c=Depends(conn)):
    """アプリは Authorization ヘッダー、Web 版はログイン時に発行する Cookie でトークンを渡す。"""
    if authorization and authorization.startswith("Bearer "):
        token = authorization[7:]
    else:
        token = vf_token
    if not token:
        raise HTTPException(401, "トークンがありません")
    if not db.check_token(c, token):
        raise HTTPException(401, "トークンが無効です")


IMMUTABLE = {"Cache-Control": "private, max-age=31536000, immutable"}


def folder_dict(c, row) -> dict:
    fid = row["id"]
    count = c.execute("SELECT COUNT(*) FROM items WHERE folder_id = ? AND deleted_at IS NULL", (fid,)).fetchone()[0]
    children = c.execute("SELECT COUNT(*) FROM folders WHERE parent_id = ? AND deleted_at IS NULL", (fid,)).fetchone()[0]
    cover = (row["cover_image_id"],) if row["cover_image_id"] is not None else None
    if cover is None:
        cover = c.execute(
            """SELECT image_id FROM items WHERE folder_id = ? AND deleted_at IS NULL
               ORDER BY position LIMIT 1""",
            (fid,),
        ).fetchone()
    if cover is None:
        cover = c.execute(
            """SELECT i.image_id FROM items i JOIN folders f ON f.id = i.folder_id
               WHERE f.parent_id = ? AND f.deleted_at IS NULL AND i.deleted_at IS NULL
               ORDER BY f.position, i.position LIMIT 1""",
            (fid,),
        ).fetchone()
    return {
        "id": fid,
        "parent_id": row["parent_id"],
        "name": row["name"],
        "position": row["position"],
        "item_count": count,
        "child_count": children,
        "cover_image_id": cover[0] if cover else None,
        "cover_is_custom": row["cover_image_id"] is not None,
        "sort_mode": row["sort_mode"],
        "child_sort_mode": db.folder_sort_mode(c, fid),
        "cover_crop_x": row["cover_crop_x"],
        "cover_crop_y": row["cover_crop_y"],
        "cover_crop_zoom": row["cover_crop_zoom"],
    }


@app.get("/api/health")
def health():
    return {"ok": True}


class MoveBody(BaseModel):
    to_index: int


@app.get("/api/folders", dependencies=[Depends(auth)])
def list_folders(parent_id: int | None = None, c=Depends(conn)):
    return [folder_dict(c, r) for r in db.ordered_folders(c, parent_id)]


class FolderSortBody(BaseModel):
    parent_id: int | None = None
    mode: str


@app.post("/api/folders/sort-children", dependencies=[Depends(auth)])
def sort_children(body: FolderSortBody, c=Depends(conn)):
    if body.mode not in ("name", "manual"):
        raise HTTPException(400, "mode は name か manual です")
    db.set_folder_sort_mode(c, body.parent_id, body.mode)
    c.commit()
    return list_folders(body.parent_id, c)


@app.post("/api/folders/{folder_id}/move", dependencies=[Depends(auth)])
def move_folder(folder_id: int, body: MoveBody, c=Depends(conn)):
    try:
        db.move_folder(c, folder_id, body.to_index)
    except db.FolderError as e:
        raise HTTPException(404, str(e))
    c.commit()
    return {"ok": True}


@app.get("/api/folders/{folder_id}", dependencies=[Depends(auth)])
def get_folder(folder_id: int, c=Depends(conn)):
    row = c.execute("SELECT * FROM folders WHERE id = ?", (folder_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "フォルダがありません")
    return folder_dict(c, row)


class NewFolder(BaseModel):
    name: str
    parent_id: int | None = None


@app.post("/api/folders", dependencies=[Depends(auth)], status_code=201)
def create_folder(body: NewFolder, c=Depends(conn)):
    try:
        fid = db.create_folder(c, body.name, body.parent_id)
    except db.FolderError as e:
        raise HTTPException(400, str(e))
    c.commit()
    return get_folder(fid, c)


class FolderPatch(BaseModel):
    name: str | None = None
    cover_image_id: int | None = None
    clear_cover: bool = False
    cover_crop_x: float | None = None
    cover_crop_y: float | None = None
    cover_crop_zoom: float | None = None


@app.patch("/api/folders/{folder_id}", dependencies=[Depends(auth)])
def patch_folder(folder_id: int, body: FolderPatch, c=Depends(conn)):
    if c.execute("SELECT 1 FROM folders WHERE id = ?", (folder_id,)).fetchone() is None:
        raise HTTPException(404, "フォルダがありません")
    try:
        if body.name is not None:
            db.rename_folder(c, folder_id, body.name)
    except db.FolderError as e:
        raise HTTPException(400, str(e))
    reset_crop = "cover_crop_x = 0.5, cover_crop_y = 0.5, cover_crop_zoom = 1.0"
    if body.clear_cover:
        c.execute(f"UPDATE folders SET cover_image_id = NULL, {reset_crop} WHERE id = ?", (folder_id,))
    elif body.cover_image_id is not None:
        _image(c, body.cover_image_id)
        c.execute(f"UPDATE folders SET cover_image_id = ?, {reset_crop} WHERE id = ?", (body.cover_image_id, folder_id))
    if body.cover_crop_x is not None:
        c.execute("UPDATE folders SET cover_crop_x = ? WHERE id = ?", (min(max(body.cover_crop_x, 0.0), 1.0), folder_id))
    if body.cover_crop_y is not None:
        c.execute("UPDATE folders SET cover_crop_y = ? WHERE id = ?", (min(max(body.cover_crop_y, 0.0), 1.0), folder_id))
    if body.cover_crop_zoom is not None:
        c.execute("UPDATE folders SET cover_crop_zoom = ? WHERE id = ?", (min(max(body.cover_crop_zoom, 1.0), 8.0), folder_id))
    c.commit()
    return get_folder(folder_id, c)


@app.delete("/api/folders/{folder_id}", dependencies=[Depends(auth)])
def delete_folder(folder_id: int, c=Depends(conn)):
    if c.execute("SELECT 1 FROM folders WHERE id = ?", (folder_id,)).fetchone() is None:
        raise HTTPException(404, "フォルダがありません")
    db.trash_folder(c, folder_id)
    c.commit()
    return {"ok": True}


class SortBody(BaseModel):
    mode: str


@app.post("/api/folders/{folder_id}/sort", dependencies=[Depends(auth)])
def sort_folder(folder_id: int, body: SortBody, c=Depends(conn)):
    if body.mode not in ("name", "manual"):
        raise HTTPException(400, "mode は name か manual です")
    if c.execute("SELECT 1 FROM folders WHERE id = ?", (folder_id,)).fetchone() is None:
        raise HTTPException(404, "フォルダがありません")
    db.set_sort_mode(c, folder_id, body.mode)
    c.commit()
    return get_folder(folder_id, c)


class ItemPatch(BaseModel):
    crop_x: float | None = None
    crop_y: float | None = None
    crop_zoom: float | None = None
    rotation: float | None = None


@app.patch("/api/items/{item_id}", dependencies=[Depends(auth)])
def patch_item(item_id: int, body: ItemPatch, c=Depends(conn)):
    if c.execute("SELECT 1 FROM items WHERE id = ?", (item_id,)).fetchone() is None:
        raise HTTPException(404, "画像がありません")
    if body.crop_x is not None:
        c.execute("UPDATE items SET crop_x = ? WHERE id = ?", (min(max(body.crop_x, 0.0), 1.0), item_id))
    if body.crop_y is not None:
        c.execute("UPDATE items SET crop_y = ? WHERE id = ?", (min(max(body.crop_y, 0.0), 1.0), item_id))
    if body.crop_zoom is not None:
        c.execute("UPDATE items SET crop_zoom = ? WHERE id = ?", (min(max(body.crop_zoom, 1.0), 8.0), item_id))
    if body.rotation is not None:
        c.execute("UPDATE items SET rotation = ? WHERE id = ?", (round(body.rotation % 360.0, 2), item_id))
    c.commit()
    return {"ok": True}


@app.post("/api/items/{item_id}/move", dependencies=[Depends(auth)])
def move_item(item_id: int, body: MoveBody, c=Depends(conn)):
    try:
        fid = db.move_item(c, item_id, body.to_index)
    except db.FolderError as e:
        raise HTTPException(404, str(e))
    c.commit()
    return get_folder(fid, c)


class DeleteItems(BaseModel):
    ids: list[int]


@app.post("/api/items/delete", dependencies=[Depends(auth)])
def delete_items(body: DeleteItems, c=Depends(conn)):
    db.trash_items(c, body.ids)
    c.commit()
    return {"ok": True}


# ---- 最近削除した項目 ----

def _purge(c, folder_ids: list[int], item_ids: list[int]) -> int:
    gone = db.purge_items(c, item_ids)
    for fid in folder_ids:
        gone += db.purge_folder(c, fid)
    return _purge_images(c, sorted(set(gone)))


@app.get("/api/trash", dependencies=[Depends(auth)])
def get_trash(c=Depends(conn)):
    old_folders, old_items = db.expired(c)
    if old_folders or old_items:
        _purge(c, old_folders, old_items)
        c.commit()
    folders, items = db.trash_contents(c)
    out_folders = []
    for f in folders:
        n = c.execute(
            """SELECT COUNT(*) FROM items WHERE folder_id = ?
               OR folder_id IN (SELECT id FROM folders WHERE parent_id = ?)""", (f["id"], f["id"])).fetchone()[0]
        cover = f["cover_image_id"] or (c.execute(
            "SELECT image_id FROM items WHERE folder_id = ? ORDER BY position LIMIT 1", (f["id"],)).fetchone() or [None])[0]
        out_folders.append({"id": f["id"], "name": f["name"], "parent_id": f["parent_id"],
                            "item_count": n, "cover_image_id": cover, "deleted_at": f["deleted_at"]})
    out_items = [{"id": i["id"], "image_id": i["image_id"], "folder_id": i["folder_id"],
                  "folder_name": i["folder_name"], "original_name": i["original_name"],
                  "width": i["width"], "height": i["height"], "deleted_at": i["deleted_at"]} for i in items]
    return {"days": db.TRASH_DAYS, "folders": out_folders, "items": out_items}


class TrashBody(BaseModel):
    folder_ids: list[int] = []
    item_ids: list[int] = []


@app.post("/api/trash/restore", dependencies=[Depends(auth)])
def restore_trash(body: TrashBody, c=Depends(conn)):
    for fid in body.folder_ids:
        db.restore_folder(c, fid)
    db.restore_items(c, body.item_ids)
    c.commit()
    return {"ok": True}


@app.post("/api/trash/purge", dependencies=[Depends(auth)])
def purge_trash(body: TrashBody, c=Depends(conn)):
    # 誤って使用中のものを消さないよう、最近削除した項目にあるものだけを対象にする
    folders, items = db.trash_contents(c)
    fids = [f["id"] for f in folders if f["id"] in set(body.folder_ids)]
    iids = [i["id"] for i in items if i["id"] in set(body.item_ids)]
    removed = _purge(c, fids, iids)
    c.commit()
    return {"deleted_images": removed}


@app.post("/api/trash/empty", dependencies=[Depends(auth)])
def empty_trash(c=Depends(conn)):
    folders, items = db.trash_contents(c)
    removed = _purge(c, [f["id"] for f in folders], [i["id"] for i in items])
    c.commit()
    return {"deleted_images": removed}


# ---- 移動 ----

class MoveItemsTo(BaseModel):
    ids: list[int]
    folder_id: int


@app.post("/api/items/move-to", dependencies=[Depends(auth)])
def move_items_to(body: MoveItemsTo, c=Depends(conn)):
    try:
        n = db.move_items_to(c, body.ids, body.folder_id)
    except db.FolderError as e:
        raise HTTPException(400, str(e))
    c.commit()
    return {"moved": n}


class MoveFolderTo(BaseModel):
    parent_id: int | None = None


@app.post("/api/folders/{folder_id}/move-to", dependencies=[Depends(auth)])
def move_folder_to(folder_id: int, body: MoveFolderTo, c=Depends(conn)):
    try:
        db.move_folder_to(c, folder_id, body.parent_id)
    except db.FolderError as e:
        raise HTTPException(400, str(e))
    c.commit()
    return get_folder(folder_id, c)


# ---- 情報 ----

@app.get("/api/stats", dependencies=[Depends(auth)])
def stats(c=Depends(conn)):
    usage = shutil.disk_usage(config.DATA_DIR)
    return {
        "images": c.execute("SELECT COUNT(*) FROM images").fetchone()[0],
        "items": c.execute("SELECT COUNT(*) FROM items WHERE deleted_at IS NULL").fetchone()[0],
        "folders": c.execute("SELECT COUNT(*) FROM folders WHERE deleted_at IS NULL").fetchone()[0],
        "trash_items": c.execute("SELECT COUNT(*) FROM items WHERE deleted_at IS NOT NULL").fetchone()[0],
        "favorites": db.favorite_count(c),
        "originals_bytes": c.execute("SELECT COALESCE(SUM(bytes), 0) FROM images").fetchone()[0],
        "disk_total": usage.total,
        "disk_used": usage.used,
    }


def _purge_images(c, image_ids: list[int]) -> int:
    """どこからも参照されない画像を、ファイルごと完全に消す。"""
    for iid in image_ids:
        row = c.execute("SELECT sha256, ext FROM images WHERE id = ?", (iid,)).fetchone()
        if row is None:
            continue
        c.execute("UPDATE folders SET cover_image_id = NULL WHERE cover_image_id = ?", (iid,))
        c.execute("DELETE FROM images WHERE id = ?", (iid,))
        storage.remove_files(row["sha256"], row["ext"])
    return len(image_ids)


@app.get("/api/folders/{folder_id}/items", dependencies=[Depends(auth)])
def list_items(
    folder_id: int,
    offset: int = Query(0, ge=0),
    limit: int = Query(500, ge=1, le=5000),
    c=Depends(conn),
):
    total = c.execute("SELECT COUNT(*) FROM items WHERE folder_id = ? AND deleted_at IS NULL", (folder_id,)).fetchone()[0]
    rows = c.execute(
        """SELECT it.id, it.image_id, it.position, it.crop_x, it.crop_y, it.crop_zoom, it.rotation,
                  it.original_name, im.width, im.height, im.ext, it.favorited_at IS NOT NULL AS favorite
           FROM items it JOIN images im ON im.id = it.image_id
           WHERE it.folder_id = ? AND it.deleted_at IS NULL ORDER BY it.position LIMIT ? OFFSET ?""",
        (folder_id, limit, offset),
    ).fetchall()
    return {"total": total, "offset": offset, "items": [_item_dict(r) for r in rows]}


def _item_dict(row) -> dict:
    d = dict(row)
    d["favorite"] = bool(d["favorite"])
    return d


# ---- お気に入り ----

class FavoriteBody(BaseModel):
    ids: list[int]
    favorite: bool = True


@app.post("/api/items/favorite", dependencies=[Depends(auth)])
def favorite_items(body: FavoriteBody, c=Depends(conn)):
    db.set_favorite(c, body.ids, body.favorite)
    c.commit()
    return {"ok": True}


@app.get("/api/favorites", dependencies=[Depends(auth)])
def list_favorites(offset: int = Query(0, ge=0), limit: int = Query(500, ge=1, le=5000), c=Depends(conn)):
    rows = db.favorites(c, offset, limit)
    return {"total": db.favorite_count(c), "offset": offset, "items": [_item_dict(r) for r in rows]}


# ---- 統計 ----

class ViewEntry(BaseModel):
    id: int
    count: int
    seconds: float


class ViewsBody(BaseModel):
    batch_id: str
    views: list[ViewEntry]


@app.post("/api/items/views", dependencies=[Depends(auth)])
def add_views(body: ViewsBody, c=Depends(conn)):
    if not body.batch_id or len(body.batch_id) > 64:
        raise HTTPException(400, "batch_id が正しくありません")
    added = db.add_views(c, body.batch_id, [(v.id, v.count, v.seconds) for v in body.views])
    c.commit()
    return {"ok": True, "duplicate": not added}


@app.get("/api/ranking", dependencies=[Depends(auth)])
def get_ranking(kind: str = Query("time"), limit: int = Query(20, ge=1, le=100), c=Depends(conn)):
    if kind not in ("time", "count"):
        raise HTTPException(400, "kind は time か count です")
    return {"kind": kind, "items": [_item_dict(r) for r in db.ranking(c, kind, limit)]}


def _image(c, image_id: int):
    row = c.execute("SELECT * FROM images WHERE id = ?", (image_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "画像がありません")
    return row


@app.get("/api/images/{image_id}/thumb", dependencies=[Depends(auth)])
def get_thumb(image_id: int, c=Depends(conn)):
    row = _image(c, image_id)
    return FileResponse(storage.thumb_path(row["sha256"]), media_type="image/jpeg", headers=IMMUTABLE)


@app.get("/api/images/{image_id}/medium", dependencies=[Depends(auth)])
def get_medium(image_id: int, c=Depends(conn)):
    row = _image(c, image_id)
    path = storage.ensure_medium(row["sha256"], row["ext"])
    return FileResponse(path, media_type="image/jpeg", headers=IMMUTABLE)


@app.get("/api/images/{image_id}/original", dependencies=[Depends(auth)])
def get_original(image_id: int, c=Depends(conn)):
    row = _image(c, image_id)
    return FileResponse(
        storage.original_path(row["sha256"], row["ext"]),
        media_type=config.MEDIA_TYPES[row["ext"]],
        headers=IMMUTABLE,
    )


@app.post("/api/folders/{folder_id}/items", dependencies=[Depends(auth)], status_code=201)
def upload(folder_id: int, file: UploadFile = File(...), c=Depends(conn)):
    if c.execute("SELECT 1 FROM folders WHERE id = ?", (folder_id,)).fetchone() is None:
        raise HTTPException(404, "フォルダがありません")
    name = file.filename or "upload"
    if storage.normalize_ext(name) is None:
        raise HTTPException(400, "対応していない形式です")
    tmp_dir = config.DATA_DIR / "tmp"
    tmp_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=tmp_dir, suffix=Path(name).suffix, delete=False) as tmp:
        shutil.copyfileobj(file.file, tmp)
    tmp_path = Path(tmp.name)
    try:
        res = storage.process_file(str(tmp_path))
    finally:
        tmp_path.unlink(missing_ok=True)
    if "error" in res:
        raise HTTPException(400, f"画像を読めません: {res['error']}")
    img = db.find_image(c, res["sha256"])
    image_id = img["id"] if img else db.insert_image(
        c, res["sha256"], res["ext"], res["width"], res["height"], res["bytes"]
    )
    item_id = db.add_item(c, folder_id, image_id, name)
    c.commit()
    return {"image_id": image_id, "item_id": item_id, "duplicate": item_id is None}


# ---- Web 版 ----

class LoginBody(BaseModel):
    token: str


@app.post("/api/login")
def login(body: LoginBody, response: Response, c=Depends(conn)):
    if not db.check_token(c, body.token.strip()):
        raise HTTPException(401, "トークンが無効です")
    response.set_cookie(COOKIE, body.token.strip(), max_age=365 * 24 * 3600,
                        httponly=True, secure=True, samesite="strict")
    return {"ok": True}


@app.post("/api/logout")
def logout(response: Response):
    response.delete_cookie(COOKIE)
    return {"ok": True}


def _download_name(row) -> str:
    name = row["original_name"]
    if not name or storage.normalize_ext(name) is None:
        name = f"{row['sha256'][:12]}.{row['ext']}"
    return name


@app.get("/api/items/{item_id}/download", dependencies=[Depends(auth)])
def download_item(item_id: int, c=Depends(conn)):
    row = c.execute(
        """SELECT it.original_name, im.sha256, im.ext FROM items it JOIN images im ON im.id = it.image_id
           WHERE it.id = ?""", (item_id,)).fetchone()
    if row is None:
        raise HTTPException(404, "画像がありません")
    return FileResponse(storage.original_path(row["sha256"], row["ext"]),
                        media_type=config.MEDIA_TYPES[row["ext"]], filename=_download_name(row))


@app.post("/api/items/zip", dependencies=[Depends(auth)])
def zip_items(ids: str = Form(...), name: str = Form("viewfans"), c=Depends(conn)):
    """選択した画像を zip にまとめてダウンロードさせる(画像は圧縮済みなので無圧縮で格納)。"""
    id_list = [int(x) for x in ids.split(",") if x.strip().isdigit()]
    if not id_list:
        raise HTTPException(400, "画像が選ばれていません")
    marks = ",".join("?" * len(id_list))
    rows = c.execute(
        f"""SELECT it.original_name, im.sha256, im.ext FROM items it JOIN images im ON im.id = it.image_id
            WHERE it.id IN ({marks}) ORDER BY it.position""", id_list).fetchall()
    tmp_dir = config.DATA_DIR / "tmp"
    tmp_dir.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=tmp_dir, suffix=".zip")
    os.close(fd)
    used: set[str] = set()
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_STORED) as z:
        for r in rows:
            arc = _download_name(r)
            stem, dot, ext = arc.rpartition(".")
            n = 1
            while arc in used:
                n += 1
                arc = f"{stem} ({n}){dot}{ext}"
            used.add(arc)
            z.write(storage.original_path(r["sha256"], r["ext"]), arc)
    safe = "".join(ch for ch in name if ch not in '\\/:*?"<>|').strip() or "viewfans"
    return FileResponse(tmp, media_type="application/zip", filename=f"{safe}.zip",
                        background=BackgroundTask(os.unlink, tmp))


# Web 版の画面(API 以外のパスはすべてここ)。必ず最後に置く
app.mount("/", StaticFiles(directory=Path(__file__).parent / "web", html=True), name="web")
