# The Viewer Window

[Contents](index.md) · [日本語](../ja/viewer.md)

This page explains what the viewer draws and how to move around in it. The panels and the status bar have a page of their own, [Panels and Status Bar](panels.md).

## The Window

The window has four parts. The left panel is titled `View`, and has the search, the controls, and the project tree. The right panel is titled `Details`. The status bar runs along the bottom. The graph view lies between the panels, and the panels cover the edges of what the camera draws.

The window is 1280 by 800 pixels unless you give `--width` and `--height`, and you can resize it. The left panel is 280 pixels wide, the right panel 320, and the status bar 24 pixels high. In a window too narrow for both panels, they shrink in proportion. The title of the window begins with `yggdra -` and names the snapshot file or the analyzed directory.

At the start the viewer shows:

- the 2D view, unless you gave `--view 3d`, with the camera fitted to the whole graph;
- every directory open and every package closed, so that the boxes are the directories and the packages;
- the edge kind `imports`, and the edge mode `module`, so that the lines are the imports between the packages of the module;
- nothing selected.

![The same graph in 3D, with each package at the height of its import layer](../images/overview-3d.png)

This is the example module in 3D (press F2, or choose `3D import layers`). The six external packages lie on the ground, in a row along one edge. The packages of the module stand higher, and the next sections explain how high and why.

## Moving Around

| Input | In 2D | In 3D |
| --- | --- | --- |
| Left drag | Pan | Orbit around the middle of the view. The pitch stays between 3 and 89 degrees |
| Right or middle drag | Pan | Pan along the ground |
| Wheel | Zoom, by a factor of 1.1 for each step | The same |
| F2, or the buttons `2D` and `3D import layers` | Switch to 3D | Switch to 2D |
| Hover | The box under the pointer gets a white outline, and the status bar names it | The same |
| Click | Selects the box under the pointer, or clears the selection when there is none | The same |
| Double-click | Selects the box, and expands it, or collapses it when it is open, if it holds anything | The same |

- A click is a press and a release at most 4 pixels apart, so a drag is no click. A double-click is a second click within 0.4 seconds and 4 pixels of the first. A drag between the two clicks makes them two single clicks.
- Where boxes overlap, the nearest one under the pointer is picked. In 3D that is the one that you see in front.
- The view does not hover while a mouse button is held down.
- The camera and the clicks ignore the pointer while it is over a panel, and a drag that began on a panel stays there. The wheel over a panel scrolls the panel and does not zoom. While the search input is active, the keys go to it, so F2 does not switch the view then.
- When the window opens and whenever the view switches, the camera frames the selection, or the whole graph when nothing is selected. A camera that you have not moved since then follows a resized window.
- A click in the view selects and does not move the camera. A selection that you make in a list (the search, the project tree, or the details) frames the selection.
- The Escape key does nothing in the view. It never closes the window.

## What the Boxes Are

A box is a directory, or a node of the snapshot. The boxes nest the way the code does:

- a directory holds directories and packages;
- a package holds its types, interfaces, and functions;
- a type or an interface holds its methods.

At the start only the directories and the packages are shown. The boxes of what a package or a type holds appear inside it when you expand it (see Expanding and Collapsing, below). The legend of the left panel uses these names for the boxes, and the boxes have these colors:

| Box | Name in the legend | Color |
| --- | --- | --- |
| A directory | `directory` | Slate |
| A package of the module | `module package` | Green |
| An external package | `external package` | Khaki |
| A type | `type` | Violet |
| An interface | `interface` | Plum |
| A function | `function` | Blue |
| A method | `method` | Slate teal |
| A type, interface, function, or method of an external package | `external type, interface, function, or method` | Light khaki |

- The size of a package follows what it holds. Its area is in proportion to 1 plus the number of its declarations and methods, so a big package is a big box. Boxes of the module never change their places and sizes when you expand or collapse something.
- All external packages are in one directory that is named `external`. Each of them counts as one unit of size, whatever it contains, because the snapshot records only the external declarations that a call reaches. When you expand one, its declarations are small.
- A package is named by the name in its `package` clause, such as `main`, and not by its path. Two packages can have the same name. The status bar and the details give the ID, which tells them apart.
- A directory is named along the top of its box. The directory of the module root is named `.`.

## Heights in 3D: Import Layers

The 3D view draws the same boxes, and gives each package a height by its import layer:

- A package that imports nothing is on layer 0. Every external package is on layer 0, because no edge starts at external code.
- Any other package is on the layer that is one more than the highest layer among the packages that it imports. An import that would close a cycle is left out of this count.
- The directories lie on the ground. A declaration stands on the top of its package, and a method on the top of its type or interface. Declarations are thin, and do not change the layer of their package.

In the example module, `util` and `shapes` import only external packages, so they are on layer 1. `basic` imports both of them, so it is on layer 2, and `main` imports `basic`, so it is on layer 3. So a package always stands higher than every package that it imports. In 2D the boxes differ in height only by a thin step for each level of nesting, which you cannot see from above.

## Lines and Marks

yggdra shows one kind of edge at a time. The control `edge kind` in the left panel chooses it. The lines are the edges between the boxes that are shown.

- A solid line is an import (`imports`), or a call of a function or of a method of a type (`calls`).
- A dashed line is a call of a method of an interface. The analysis knows the interface and its method, and cannot name the code that runs. The dashes lie beside any solid line between the same two boxes.
- A red cross on the top of a box marks calls that have no target. They are unresolved: the analysis found a call that goes through a function value, or through an interface that is written in place, and cannot say which function it calls. A box that holds such calls in boxes that are collapsed has the cross too. Only the kind `calls` has them.
- A line starts and ends over the middle of a box, a little above it.
- A relationship inside one box has no line. The details list it.
- A line between two collapsed boxes adds up the edges of everything inside them. The details give the sites of every edge that a line holds.
- Lines are pale. While something is selected, the lines that are not highlighted get fainter, and the highlighted ones are orange or cyan (see Selecting). The edge mode decides which lines and crosses are drawn.

## Selecting

Click a box to select it: a package, a directory, a declaration, or a method. The selected box turns magenta, with a white outline, and every other box gets a role:

| Role | Color | Which boxes |
| --- | --- | --- |
| Selected | Magenta | The box that you clicked. For an open directory, also every box shown inside it |
| Imports or calls | Orange | What the selection imports (kind `imports`) or calls (kind `calls`) |
| Imported or called by | Cyan | What imports the selection, or calls it. A box that is both gets cyan |
| None | Dimmed toward the background | Every other box, while anything is selected |

![The package basic selected in 3D: orange for the packages that it imports, cyan for the package that imports it](../images/selected-3d.png)

In the picture, `basic` is selected. `shapes` and `util` are orange, because `basic` imports them. `main` is cyan, because it imports `basic`. The external packages are dimmed, because the edge mode `module` leaves them out. The lines to the neighbours are orange and cyan too.

- With the edge kind `imports`, a click on a package gives the roles of its imports. A click on a declaration gives the roles of its package, which keeps its own color.
- With the edge kind `calls`, a click on a declaration gives the roles of its calls: orange for the boxes that it calls, and cyan for the boxes that call it. When the boxes that it calls are collapsed, the box that holds them has the role.
- The control `hops` (1 to 5, and 1 at the start) says how far the roles reach. With 2, the roles reach what the neighbours import or call too.
- The control `edges` chooses which lines are drawn. `module` draws the edges between boxes of the module, and gives external boxes no role. `all` draws every edge, the external packages included, and they get roles. `selection` draws only the edges that touch the selection, and none when nothing is selected.
- A closed directory that you select works as one box that holds its packages: its neighbours are the boxes that its edges reach. An open directory is selected with every box inside it, and has no neighbours.
- Click on nothing to clear the selection.

## Expanding and Collapsing

A box that holds something can be opened. Double-click it, or use the arrow of its row in the project tree. A package then shows its types, interfaces, and functions inside its box, and a type or an interface shows its methods. Double-click again to close it. A directory opens and closes the same way, and a closed directory is a box that stands for all the packages below it. A box that holds nothing does not open, and a double-click on it only selects it.

No box moves. The boxes are laid out once, and an open box only shows what it already had room for. A selection that you make in a list opens everything that holds the selected box, so that you can see it.

When a box is closed, it stands for what is inside it: the lines of the hidden boxes end at it, and the details of the box have extra sections for them (see Details: Selection in [Panels and Status Bar](panels.md)).

![A function selected in the kind calls, inside its opened package](../images/calls-declaration.png)

The picture shows a second example module, `example.com/calls`, with the edge kind `calls` and the edge mode `all`. The package `calls` is open. Its types are violet and plum, and its functions are blue. The function `Mixed` is selected. It calls a function (`Helper`) and a method of an interface (`Serve`), both in the closed package `other`, which is orange, and it has one call without a target. Red crosses mark the boxes that have such calls, and dashed lines are calls of methods of interfaces. The right panel lists the calls of `Mixed`, and the status bar shows the box under the pointer.

## Names on the Boxes

The viewer writes a name on a box when it fits on the screen: a package, a type, an interface, a function, or a method inside its box, and a directory, or an open box, along its top. A name that would overlap a name placed before it is left out, and at most 400 names are drawn. Zoom in to see more of them.

- The names of the selected box and of the boxes with a role are always drawn. A name that does not fit goes above its box, on a dark background.
- The names are drawn over the picture, so the name of a box that lies behind another box can show over the box in front.
- The built-in font has no glyphs for non-Latin text. Every character of such a name is shown as `?`, in the view and in the panels. The text itself is in the snapshot unchanged.
