package app.lelvo.android.collections

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.lelvo.android.R
import app.lelvo.core.search.PersonCluster

/**
 * Step 10 (Plus): Native Material 3 People & Pets screen.
 * Powered by `PeopleClustering` + `PeopleOverrides` (local photos only — never downloads cloud files for ML).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PeopleScreen(
    clusters: List<PersonCluster>,
    onRename: (clusterId: String, name: String) -> Unit,
    onToggleHide: (clusterId: String, hidden: Boolean) -> Unit,
    onBack: () -> Unit,
) {
    var showHidden by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<PersonCluster?>(null) }
    var draftName by remember { mutableStateOf("") }
    val visible = remember(clusters, showHidden) { clusters.filter { showHidden || !it.isHidden } }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("People & Pets") },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(painterResource(R.drawable.ic_arrow_back), "Back")
                    }
                },
                actions = {
                    TextButton(onClick = { showHidden = !showHidden }) {
                        Text(if (showHidden) "Hide ignored" else "Show hidden")
                    }
                },
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            if (visible.isEmpty()) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .weight(1f)
                        .padding(32.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center,
                ) {
                    Text("No people grouped yet", style = MaterialTheme.typography.titleMedium)
                    Text(
                        "Face grouping runs privately on photos stored on this phone. Cloud photos are never downloaded for grouping.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        textAlign = TextAlign.Center,
                        modifier = Modifier.padding(top = 8.dp),
                    )
                }
            } else {
                LazyVerticalGrid(
                    columns = GridCells.Adaptive(minSize = 104.dp),
                    contentPadding = PaddingValues(16.dp),
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                    verticalArrangement = Arrangement.spacedBy(16.dp),
                    modifier = Modifier.weight(1f).navigationBarsPadding(),
                ) {
                    items(visible, key = { it.id }) { cluster ->
                        Column(
                            horizontalAlignment = Alignment.CenterHorizontally,
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable {
                                    draftName = cluster.name ?: ""
                                    editing = cluster
                                },
                        ) {
                            Surface(
                                shape = CircleShape,
                                color = MaterialTheme.colorScheme.surfaceVariant,
                                modifier = Modifier.size(80.dp),
                            ) {
                                Icon(
                                    painterResource(R.drawable.ic_image),
                                    contentDescription = cluster.name ?: "Person",
                                    modifier = Modifier.padding(20.dp),
                                )
                            }
                            Text(
                                cluster.name ?: "Add name",
                                style = MaterialTheme.typography.bodyMedium,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.padding(top = 6.dp),
                            )
                            Text(
                                "${cluster.photoKeys.size} ${if (cluster.photoKeys.size == 1) "photo" else "photos"}",
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
            }
        }
    }

    editing?.let { cluster ->
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text("Edit person") },
            text = {
                OutlinedTextField(
                    value = draftName,
                    onValueChange = { draftName = it },
                    label = { Text("Name") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    onRename(cluster.id, draftName)
                    editing = null
                }) { Text("Save") }
            },
            dismissButton = {
                TextButton(onClick = {
                    onToggleHide(cluster.id, !cluster.isHidden)
                    editing = null
                }) { Text(if (cluster.isHidden) "Unhide" else "Hide") }
            },
        )
    }
}
