// Keep this file free of other imports. MapKit alone exposes the coordinate.
import MapKit

func regionFromMapKitImport() -> MKCoordinateRegion {
    let center = CLLocationCoordinate2D(latitude: 37.8, longitude: -122.43)
    return MKCoordinateRegion(center: center, span: MKCoordinateSpan(latitudeDelta: 1, longitudeDelta: 2))
}
