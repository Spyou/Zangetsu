package com.spyou.watch_app.download

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.File
import java.util.concurrent.Callable
import java.util.concurrent.Executors

/** Reads a folder the user picked with the system picker. */
object DocumentTree {
    // Show / chapter / file is three deep, plus the picked folder's own parents.
    private const val MAX_DEPTH = 5

    // Each folder is its own slow query, and a library can hold a thousand of
    // them. The provider answers several at once.
    private const val THREADS = 8

    // Queried directly: DocumentFile asks for each name and size separately.
    private val columns = arrayOf(
        Document.COLUMN_DOCUMENT_ID,
        Document.COLUMN_DISPLAY_NAME,
        Document.COLUMN_MIME_TYPE,
        Document.COLUMN_SIZE,
        Document.COLUMN_LAST_MODIFIED,
    )

    private class Folder(val id: String, val prefix: String)

    private class Listing(val folders: List<Folder>, val files: List<Map<String, Any?>>)

    /** `{uri, path, size, modified}` for each file, with `path` relative to [tree]. */
    fun scan(context: Context, tree: Uri): List<Map<String, Any?>> {
        val out = ArrayList<Map<String, Any?>>()
        val pool = Executors.newFixedThreadPool(THREADS)
        try {
            var level = listOf(Folder(DocumentsContract.getTreeDocumentId(tree), ""))
            repeat(MAX_DEPTH) {
                val listings = pool
                    .invokeAll(level.map { f -> Callable { list(context, tree, f) } })
                    .map { it.get() }
                listings.forEach { out.addAll(it.files) }
                level = listings.flatMap { it.folders }
            }
        } finally {
            pool.shutdown()
        }
        return out
    }

    private fun list(context: Context, tree: Uri, folder: Folder): Listing {
        val folders = ArrayList<Folder>()
        val files = ArrayList<Map<String, Any?>>()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, folder.id)
        context.contentResolver.query(children, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getString(0) ?: continue
                val path = folder.prefix + (c.getString(1) ?: continue)
                if (c.getString(2) == Document.MIME_TYPE_DIR) {
                    folders.add(Folder(id, "$path/"))
                    continue
                }
                files.add(
                    mapOf(
                        "uri" to DocumentsContract.buildDocumentUriUsingTree(tree, id).toString(),
                        "path" to path,
                        "size" to if (c.isNull(3)) 0L else c.getLong(3),
                        "modified" to if (c.isNull(4)) 0L else c.getLong(4),
                    ),
                )
            }
        }
        return Listing(folders, files)
    }

    /** The document called [name] directly inside [dir]. One query, where
     * DocumentFile.findFile makes one for every file it passes. */
    fun child(context: Context, dir: Uri, name: String): Uri? {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(
            dir, DocumentsContract.getDocumentId(dir),
        )
        context.contentResolver.query(children, columns, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                if (c.getString(1) == name) {
                    return DocumentsContract.buildDocumentUriUsingTree(dir, c.getString(0))
                }
            }
        }
        return null
    }

    /** The folder [names] deep inside [tree], created where it's missing. */
    fun folder(context: Context, tree: Uri, names: List<String>): Uri {
        val start = if (DocumentsContract.isDocumentUri(context, tree)) {
            tree
        } else {
            DocumentsContract.buildDocumentUriUsingTree(
                tree, DocumentsContract.getTreeDocumentId(tree),
            )
        }
        return names.fold(start) { dir, name ->
            child(context, dir, name) ?: DocumentsContract.createDocument(
                context.contentResolver, dir, Document.MIME_TYPE_DIR, name,
            )!!
        }
    }

    /** Moves [from] into [dir], replacing a file of the same name. */
    fun moveInto(context: Context, from: File, dir: Uri, name: String, mime: String): Uri {
        val resolver = context.contentResolver
        // An old copy that won't go isn't a reason to lose the new one.
        runCatching {
            child(context, dir, name)?.let { DocumentsContract.deleteDocument(resolver, it) }
        }
        val doc = DocumentsContract.createDocument(resolver, dir, mime, name)!!
        try {
            resolver.openOutputStream(doc)!!.use { out -> from.inputStream().use { it.copyTo(out) } }
        } catch (e: Exception) {
            // Don't leave half a file that looks finished.
            runCatching { DocumentsContract.deleteDocument(resolver, doc) }
            throw e
        }
        from.delete()
        return doc
    }

    /** Deletes [files], then any folder that leaves empty, but never the picked
     * folder itself. Returns whether every file is gone. */
    fun delete(context: Context, files: List<Uri>): Boolean {
        val resolver = context.contentResolver
        val gone = files.filter { file ->
            try {
                DocumentsContract.deleteDocument(resolver, file)
            } catch (e: Exception) {
                false
            }
        }
        val folders = gone.map { it to DocumentsContract.getDocumentId(it).substringBeforeLast('/', "") }
        for ((file, folder) in folders.distinctBy { it.second }) {
            val top = DocumentsContract.getTreeDocumentId(file)
            var id = folder
            // Only storage whose ids are paths; anywhere else this stops at once.
            while (id.startsWith("$top/")) {
                val dir = DocumentsContract.buildDocumentUriUsingTree(file, id)
                val removed = try {
                    val inside = list(context, file, Folder(id, ""))
                    inside.files.isEmpty() && inside.folders.isEmpty() &&
                        DocumentsContract.deleteDocument(resolver, dir)
                } catch (e: Exception) {
                    false
                }
                if (!removed) break
                id = id.substringBeforeLast('/', "")
            }
        }
        return gone.size == files.size
    }

    fun copy(context: Context, from: Uri, to: File): Boolean = try {
        val input = context.contentResolver.openInputStream(from)
        input?.use { source -> to.outputStream().use { source.copyTo(it) } }
        input != null
    } catch (e: Exception) {
        to.delete()
        false
    }
}
