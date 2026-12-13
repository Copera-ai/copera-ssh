import { FileQuestion, TriangleAlert } from 'lucide-react';
import { Link, useRouteError } from 'react-router';
import { EmptyState } from 'src/components/common/states';
import { Button } from 'src/components/ui/button';

export function NotFoundPage() {
  return (
    <div className="mx-auto max-w-[800px] px-4 py-16 sm:px-6">
      <EmptyState
        icon={FileQuestion}
        title="Page not found"
        description="The page you are looking for does not exist."
        action={
          <Button asChild>
            <Link to="/">Go to your account</Link>
          </Button>
        }
      />
    </div>
  );
}

export function RouteErrorPage() {
  const error = useRouteError();
  if (error) console.error(error);
  return (
    <div className="grid min-h-dvh place-items-center bg-background p-6">
      <EmptyState
        icon={TriangleAlert}
        title="Something went wrong"
        description="Reload the page to try again."
        action={
          <Button onClick={() => window.location.reload()}>Reload</Button>
        }
      />
    </div>
  );
}
